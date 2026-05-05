import os
import re
import traceback
from typing import List

import structlog
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from langchain_core.prompts import PromptTemplate
from langchain_core.output_parsers import StrOutputParser
from langchain_community.llms.fake import FakeListLLM
from openinference.instrumentation.langchain import LangChainInstrumentor
from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.propagate import set_global_textmap
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator
from prometheus_fastapi_instrumentator import Instrumentator
from pydantic import BaseModel

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
OTEL_COLLECTOR_HOST = os.getenv(
    "OTEL_COLLECTOR_HOST", "otel-collector.observability.svc.cluster.local"
)
SERVICE_NAME = os.getenv("SERVICE_NAME", "recommendation-agent")

# ---------------------------------------------------------------------------
# OpenTelemetry setup
# ---------------------------------------------------------------------------
resource = Resource.create({"service.name": SERVICE_NAME})
tracer_provider = TracerProvider(resource=resource)

otlp_exporter = OTLPSpanExporter(
    endpoint=f"{OTEL_COLLECTOR_HOST}:4317",
    insecure=True,
)
tracer_provider.add_span_processor(BatchSpanProcessor(otlp_exporter))
trace.set_tracer_provider(tracer_provider)
set_global_textmap(TraceContextTextMapPropagator())

tracer = trace.get_tracer(SERVICE_NAME)

# ---------------------------------------------------------------------------
# OpenInference LangChain instrumentation
# (must happen after tracer_provider is set as global)
# ---------------------------------------------------------------------------
LangChainInstrumentor().instrument()

# ---------------------------------------------------------------------------
# Structlog setup
# ---------------------------------------------------------------------------
def add_otel_context(logger, method, event_dict):
    """Inject current OTEL trace_id and span_id into every log entry."""
    current_span = trace.get_current_span()
    span_context = current_span.get_span_context()
    if span_context.is_valid:
        event_dict["traceId"] = format(span_context.trace_id, "032x")
        event_dict["spanId"] = format(span_context.span_id, "016x")
    else:
        event_dict["traceId"] = None
        event_dict["spanId"] = None
    return event_dict


structlog.configure(
    processors=[
        structlog.stdlib.add_log_level,
        structlog.processors.TimeStamper(fmt="iso"),
        add_otel_context,
        structlog.processors.JSONRenderer(),
    ],
    wrapper_class=structlog.make_filtering_bound_logger(20),  # INFO
    context_class=dict,
    logger_factory=structlog.PrintLoggerFactory(),
    cache_logger_on_first_use=True,
)

logger = structlog.get_logger()

# ---------------------------------------------------------------------------
# LangChain setup
# ---------------------------------------------------------------------------
_FAKE_RESPONSES = [
    "Product A, Product C, Product E",
    "Product B, Product D, Product F",
    "Product A, Product B, Product G",
    "Product C, Product E, Product H",
    "Product D, Product F, Product I",
]

_llm = FakeListLLM(responses=_FAKE_RESPONSES)

_prompt = PromptTemplate(
    input_variables=["product_id", "user_id"],
    template=(
        "You are a recommendation engine. "
        "Suggest 3 products for a user who is interested in {product_id}. "
        "User profile: {user_id}.\n"
        "Recommendations:"
    ),
)

_chain = _prompt | _llm | StrOutputParser()

# ---------------------------------------------------------------------------
# FastAPI app
# ---------------------------------------------------------------------------
app = FastAPI(title=SERVICE_NAME)

# Prometheus metrics
Instrumentator().instrument(app).expose(app, endpoint="/metrics")

# FastAPI OTEL instrumentation
FastAPIInstrumentor().instrument_app(app)

# ---------------------------------------------------------------------------
# Pydantic models
# ---------------------------------------------------------------------------
class RecommendationRequest(BaseModel):
    product_id: str
    user_id: str = "anonymous"


class RecommendationResponse(BaseModel):
    product_id: str
    user_id: str
    items: List[str]
    agent_trace_id: str


class ApiError(BaseModel):
    error: str
    detail: str


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def _parse_recommendations(raw: str) -> List[str]:
    """Split LLM output on commas or newlines and strip whitespace."""
    parts = re.split(r"[,\n]+", raw)
    return [p.strip() for p in parts if p.strip()]


def _current_trace_id() -> str:
    span_context = trace.get_current_span().get_span_context()
    if span_context.is_valid:
        return format(span_context.trace_id, "032x")
    return "0" * 32


# ---------------------------------------------------------------------------
# Exception handler
# ---------------------------------------------------------------------------
@app.exception_handler(Exception)
async def global_exception_handler(request: Request, exc: Exception):
    if isinstance(exc, HTTPException):
        raise exc
    logger.error(
        "unhandled_exception",
        path=str(request.url),
        method=request.method,
        exception=str(exc),
        traceback=traceback.format_exc(),
    )
    return JSONResponse(
        status_code=500,
        content=ApiError(
            error="internal_server_error",
            detail=str(exc),
        ).model_dump(),
    )


# ---------------------------------------------------------------------------
# Endpoints
# ---------------------------------------------------------------------------
@app.get("/health")
async def health():
    return {"status": "ok"}


@app.post("/recommendations", response_model=RecommendationResponse)
async def get_recommendations(body: RecommendationRequest):
    with tracer.start_as_current_span("langchain.recommend") as span:
        span.set_attribute("product.id", body.product_id)
        span.set_attribute("user.id", body.user_id)

        if body.product_id == "PROD-0":
            raise ValueError(
                f"Product '{body.product_id}' is excluded from the recommendation engine: flagged for manual review"
            )

        logger.info(
            "recommendation_request",
            product_id=body.product_id,
            user_id=body.user_id,
        )

        raw_output: str = _chain.invoke(
            {"product_id": body.product_id, "user_id": body.user_id}
        )

        items = _parse_recommendations(raw_output)
        agent_trace_id = _current_trace_id()

        logger.info(
            "recommendation_response",
            product_id=body.product_id,
            user_id=body.user_id,
            items=items,
            agent_trace_id=agent_trace_id,
        )

        span.set_attribute("recommendation.item_count", len(items))

        return RecommendationResponse(
            product_id=body.product_id,
            user_id=body.user_id,
            items=items,
            agent_trace_id=agent_trace_id,
        )
