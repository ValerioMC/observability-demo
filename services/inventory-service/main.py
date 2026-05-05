import os
import traceback
from typing import List

import structlog
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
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
SERVICE_NAME = os.getenv("SERVICE_NAME", "inventory-service")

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
# FastAPI app
# ---------------------------------------------------------------------------
app = FastAPI(title=SERVICE_NAME)

# Prometheus metrics
Instrumentator().instrument(app).expose(app, endpoint="/metrics")

# FastAPI OTEL instrumentation (must happen after app is created)
FastAPIInstrumentor().instrument_app(app)

# ---------------------------------------------------------------------------
# Pydantic models
# ---------------------------------------------------------------------------
class InventoryItem(BaseModel):
    product_id: str
    available: int
    in_stock: bool
    warehouse: str


class ApiError(BaseModel):
    error: str
    detail: str


# ---------------------------------------------------------------------------
# Mock inventory data
# ---------------------------------------------------------------------------
INVENTORY: dict[str, dict] = {
    "PROD-0":  {"available": 5,   "in_stock": True,  "warehouse": "WH-EAST"},   # triggers error in recommendation-agent
    "PROD-1":  {"available": 150, "in_stock": True,  "warehouse": "WH-EAST"},
    "PROD-2":  {"available": 0,   "in_stock": False, "warehouse": "WH-EAST"},
    "PROD-3":  {"available": 42,  "in_stock": True,  "warehouse": "WH-WEST"},
    "PROD-4":  {"available": 7,   "in_stock": True,  "warehouse": "WH-CENTRAL"},
    "PROD-5":  {"available": 0,   "in_stock": False, "warehouse": "WH-WEST"},
    "PROD-6":  {"available": 300, "in_stock": True,  "warehouse": "WH-CENTRAL"},
    "PROD-7":  {"available": 1,   "in_stock": True,  "warehouse": "WH-EAST"},
    "PROD-8":  {"available": 0,   "in_stock": False, "warehouse": "WH-CENTRAL"},
    "PROD-9":  {"available": 88,  "in_stock": True,  "warehouse": "WH-WEST"},
    "PROD-10": {"available": 0,   "in_stock": False, "warehouse": "WH-EAST"},
}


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


@app.get("/inventory", response_model=List[InventoryItem])
async def list_inventory():
    return [
        InventoryItem(product_id=pid, **data)
        for pid, data in INVENTORY.items()
    ]


@app.get("/inventory/{product_id}", response_model=InventoryItem)
async def get_inventory(product_id: str):
    with tracer.start_as_current_span("inventory.lookup") as span:
        span.set_attribute("product.id", product_id)

        if product_id not in INVENTORY:
            logger.warning("product_not_found", product_id=product_id)
            raise HTTPException(status_code=404, detail=f"Product {product_id!r} not found")

        data = INVENTORY[product_id]
        item = InventoryItem(product_id=product_id, **data)

        logger.info(
            "inventory_lookup",
            product_id=product_id,
            available=item.available,
            in_stock=item.in_stock,
            warehouse=item.warehouse,
        )

        span.set_attribute("inventory.available", item.available)
        span.set_attribute("inventory.in_stock", item.in_stock)

        return item
