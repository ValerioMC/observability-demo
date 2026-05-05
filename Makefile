SHELL       := /bin/bash
.DEFAULT_GOAL := help

# ── Cluster identity ──────────────────────────────────────────────────────────
#
# Each project gets its own Minikube profile — an independent cluster with its
# own API server, state, and network.  The profile name becomes the kubectl
# context name automatically; every command below pins to it explicitly so
# the Makefile is safe to run regardless of which context is currently active
# in ~/.kube/config.
#
# Pattern (mirrors the "Working with Kubernetes locally" article):
#   minikube start -p observability-demo   → creates cluster + context
#   kubectl --context=observability-demo   → targets this cluster per-command
#   make kubeconfig-export                 → isolates this cluster per-session
#   k9s --context observability-demo       → k9s targeting this cluster
#
PROFILE          := observability-demo
NAMESPACE_OBS    := observability
NAMESPACE_APPS   := apps
GRAFANA_SVC      := kube-prometheus-stack-grafana
GRAFANA_PORT     := 3000
KUBECONFIG_FILE  := $(HOME)/.kube/$(PROFILE).yaml

# Wrappers that always target this cluster's context — safe even when another
# cluster is active in the global ~/.kube/config.
KC  := kubectl --context=$(PROFILE)
HM  := helm    --kube-context=$(PROFILE)

# ── Colours ───────────────────────────────────────────────────────────────────
RESET  := \033[0m
BOLD   := \033[1m
GREEN  := \033[32m
CYAN   := \033[36m
YELLOW := \033[33m

.PHONY: help all check-deps \
        cluster-start cluster-stop kubeconfig-export k9s \
        infra-up infra-down \
        build build-service \
        deploy undeploy redeploy \
        port-forward status logs seed \
        clean destroy

# ── Help ──────────────────────────────────────────────────────────────────────
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	| awk 'BEGIN {FS = ":.*?## "}; {printf "$(CYAN)%-24s$(RESET) %s\n", $$1, $$2}'

# ── Full lifecycle ─────────────────────────────────────────────────────────────
all: check-deps cluster-start infra-up build deploy ## Bootstrap everything from scratch
	@echo ""
	@echo "$(BOLD)$(GREEN)✓ Stack ready$(RESET)"
	@echo "  $(CYAN)make port-forward$(RESET)   start port-forwards"
	@echo "  $(CYAN)make seed$(RESET)            generate sample traffic"
	@echo "  $(CYAN)make k9s$(RESET)             open k9s on this cluster"
	@echo "  Grafana → $(CYAN)http://localhost:$(GRAFANA_PORT)$(RESET)  (admin / admin)"

# ── Prerequisites ──────────────────────────────────────────────────────────────
check-deps: ## Verify required tools (minikube, kubectl, helm, docker, k9s)
	@echo "→ Checking dependencies..."
	@command -v minikube >/dev/null 2>&1 || { echo "$(YELLOW)✗ minikube not found$(RESET)"; exit 1; }
	@command -v kubectl  >/dev/null 2>&1 || { echo "$(YELLOW)✗ kubectl not found$(RESET)";  exit 1; }
	@command -v helm     >/dev/null 2>&1 || { echo "$(YELLOW)✗ helm not found$(RESET)";     exit 1; }
	@command -v docker   >/dev/null 2>&1 || { echo "$(YELLOW)✗ docker not found$(RESET)";   exit 1; }
	@command -v k9s      >/dev/null 2>&1 \
	  && echo "$(GREEN)✓ k9s found$(RESET)" \
	  || echo "$(YELLOW)⚠ k9s not found — 'make k9s' won't work (brew install k9s)$(RESET)"
	@echo "$(GREEN)✓ Core dependencies ok$(RESET)"

# ── Cluster ────────────────────────────────────────────────────────────────────
cluster-start: ## Start Minikube profile 'observability-demo' (4 CPUs, 8 GB)
	@if minikube status -p $(PROFILE) 2>/dev/null | grep -q "Running"; then \
	  echo "$(GREEN)✓ Cluster '$(PROFILE)' already running$(RESET)"; \
	else \
	  echo "→ Starting cluster '$(PROFILE)'..."; \
	  minikube start -p $(PROFILE) --cpus 4 --memory 6144 --driver docker; \
	fi
	@$(MAKE) --no-print-directory kubeconfig-export

cluster-stop: ## Stop the cluster without losing state (minikube stop)
	minikube stop -p $(PROFILE)

# ── Kubeconfig isolation ───────────────────────────────────────────────────────
#
# Exports a standalone kubeconfig for this cluster to ~/.kube/$(PROFILE).yaml.
# Useful for per-session isolation: scripts that run against this cluster in a
# dedicated terminal without affecting the global context in ~/.kube/config.
#
#   export KUBECONFIG=~/.kube/observability-demo.yaml
#   kubectl get pods -A           # always hits this cluster
#   k9s --kubeconfig ~/.kube/observability-demo.yaml
#
# The Makefile itself does NOT require this file — it uses --context=$(PROFILE)
# on every command instead.  The export is a convenience for manual work.
#
kubeconfig-export: ## Export standalone kubeconfig → ~/.kube/$(PROFILE).yaml
	@kubectl config view --minify --context=$(PROFILE) --raw > $(KUBECONFIG_FILE) 2>/dev/null \
	  && chmod 600 $(KUBECONFIG_FILE) \
	  && echo "$(GREEN)✓ Kubeconfig: $(KUBECONFIG_FILE)$(RESET)" \
	  || echo "$(YELLOW)⚠  Could not export kubeconfig (cluster not started yet?)$(RESET)"
	@echo "  Manual use:  export KUBECONFIG=$(KUBECONFIG_FILE)"
	@echo "  k9s:         k9s --kubeconfig $(KUBECONFIG_FILE)"

# ── k9s ──────────────────────────────────────────────────────────────────────
#
# Open k9s connected to this cluster.  Two equivalent ways (see the article):
#   k9s --context observability-demo           uses the merged ~/.kube/config
#   k9s --kubeconfig ~/.kube/observability-demo.yaml   uses the isolated file
#
k9s: ## Open k9s targeting this cluster's context
	@command -v k9s >/dev/null 2>&1 || { echo "$(YELLOW)k9s not found — brew install k9s$(RESET)"; exit 1; }
	k9s --context $(PROFILE)

# ── Observability stack ────────────────────────────────────────────────────────
infra-up: ## Deploy Prometheus + Grafana + Loki + Tempo + OTEL Collector
	@echo "→ Adding Helm repos..."
	@helm repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>/dev/null || true
	@helm repo add grafana              https://grafana.github.io/helm-charts             2>/dev/null || true
	@helm repo update
	@echo "→ Creating namespaces..."
	@$(KC) apply -f infra/namespaces.yaml
	@echo "→ Installing kube-prometheus-stack (Prometheus + Grafana)..."
	@$(HM) upgrade --install kube-prometheus-stack \
	    prometheus-community/kube-prometheus-stack \
	    --namespace $(NAMESPACE_OBS) \
	    --values infra/helm/values-kube-prometheus-stack.yaml \
	    --wait --timeout 8m
	@echo "→ Installing Loki + Promtail..."
	@$(HM) upgrade --install loki grafana/loki-stack \
	    --namespace $(NAMESPACE_OBS) \
	    --values infra/helm/values-loki.yaml \
	    --wait --timeout 5m
	@echo "→ Installing Tempo..."
	@$(HM) upgrade --install tempo grafana/tempo \
	    --namespace $(NAMESPACE_OBS) \
	    --values infra/helm/values-tempo.yaml \
	    --wait --timeout 4m
	@echo "→ Deploying OTEL Collector..."
	@$(KC) apply -f infra/otel-collector/
	@$(KC) rollout status deployment/otel-collector -n $(NAMESPACE_OBS) --timeout=2m
	@echo "$(GREEN)✓ Observability stack ready$(RESET)"

infra-down: ## Remove Helm releases and OTEL Collector
	@$(HM) uninstall kube-prometheus-stack -n $(NAMESPACE_OBS) 2>/dev/null || true
	@$(HM) uninstall loki                  -n $(NAMESPACE_OBS) 2>/dev/null || true
	@$(HM) uninstall tempo                 -n $(NAMESPACE_OBS) 2>/dev/null || true
	@$(KC) delete -f infra/otel-collector/ 2>/dev/null || true
	@echo "$(GREEN)✓ Observability stack removed$(RESET)"

# ── Build ──────────────────────────────────────────────────────────────────────
#
# Images are built directly inside Minikube's Docker daemon (eval docker-env).
# No registry push needed — imagePullPolicy: Never in the K8s manifests.
#
build: ## Build all service images inside Minikube's Docker daemon
	@echo "→ Building images inside Minikube (no push needed)..."
	@eval $$(minikube -p $(PROFILE) docker-env) && \
	  docker build -t order-service:dev        services/order-service/        && \
	  docker build -t inventory-service:dev    services/inventory-service/    && \
	  docker build -t recommendation-agent:dev services/recommendation-agent/
	@echo "$(GREEN)✓ Images built$(RESET)"

build-service: ## Build one service: make build-service SVC=order-service
	@[ -n "$(SVC)" ] || { echo "Usage: make build-service SVC=<name>"; exit 1; }
	eval $$(minikube -p $(PROFILE) docker-env) && docker build -t $(SVC):dev services/$(SVC)/

# ── Deploy ─────────────────────────────────────────────────────────────────────
deploy: ## Deploy all application services
	@$(KC) apply -f services/order-service/k8s/
	@$(KC) apply -f services/inventory-service/k8s/
	@$(KC) apply -f services/recommendation-agent/k8s/
	@echo "→ Waiting for rollouts..."
	@$(KC) rollout status deployment/order-service        -n $(NAMESPACE_APPS) --timeout=3m
	@$(KC) rollout status deployment/inventory-service    -n $(NAMESPACE_APPS) --timeout=3m
	@$(KC) rollout status deployment/recommendation-agent -n $(NAMESPACE_APPS) --timeout=3m
	@echo "$(GREEN)✓ Services deployed$(RESET)"

undeploy: ## Remove all application services
	@$(KC) delete -f services/order-service/k8s/        2>/dev/null || true
	@$(KC) delete -f services/inventory-service/k8s/    2>/dev/null || true
	@$(KC) delete -f services/recommendation-agent/k8s/ 2>/dev/null || true

redeploy: ## Rebuild images and restart all services (use after code changes)
	@$(MAKE) build
	@$(KC) rollout restart deployment/order-service        -n $(NAMESPACE_APPS)
	@$(KC) rollout restart deployment/inventory-service    -n $(NAMESPACE_APPS)
	@$(KC) rollout restart deployment/recommendation-agent -n $(NAMESPACE_APPS)
	@$(KC) rollout status  deployment/order-service        -n $(NAMESPACE_APPS) --timeout=3m
	@$(KC) rollout status  deployment/inventory-service    -n $(NAMESPACE_APPS) --timeout=3m
	@$(KC) rollout status  deployment/recommendation-agent -n $(NAMESPACE_APPS) --timeout=3m
	@echo "$(GREEN)✓ Redeployed$(RESET)"

# ── Port-forwarding ────────────────────────────────────────────────────────────
port-forward: ## Forward Grafana (3000), services (8080–8082) to localhost
	@echo ""
	@echo "$(BOLD)Forwarding ports — cluster: $(PROFILE)$(RESET)"
	@echo "  $(CYAN)http://localhost:3000$(RESET)   Grafana           (admin / admin)"
	@echo "  $(CYAN)http://localhost:9090$(RESET)   Prometheus"
	@echo "  $(CYAN)http://localhost:8080$(RESET)   order-service"
	@echo "  $(CYAN)http://localhost:8081$(RESET)   inventory-service"
	@echo "  $(CYAN)http://localhost:8082$(RESET)   recommendation-agent"
	@echo ""
	@echo "Press Ctrl+C to stop all forwards."
	@echo ""
	@$(KC) port-forward -n $(NAMESPACE_OBS)  svc/$(GRAFANA_SVC)                  $(GRAFANA_PORT):80 &
	@$(KC) port-forward -n $(NAMESPACE_OBS)  svc/kube-prometheus-stack-prometheus 9090:9090          &
	@$(KC) port-forward -n $(NAMESPACE_APPS) svc/order-service                    8080:8080          &
	@$(KC) port-forward -n $(NAMESPACE_APPS) svc/inventory-service                8081:8081          &
	@$(KC) port-forward -n $(NAMESPACE_APPS) svc/recommendation-agent             8082:8082          &
	@wait

# ── Status & logs ──────────────────────────────────────────────────────────────
status: ## Show pod status in both namespaces
	@echo "$(BOLD)=== cluster: $(PROFILE) ===$(RESET)"
	@echo ""
	@echo "$(BOLD)$(NAMESPACE_OBS)$(RESET)"
	@$(KC) get pods -n $(NAMESPACE_OBS) -o wide
	@echo ""
	@echo "$(BOLD)$(NAMESPACE_APPS)$(RESET)"
	@$(KC) get pods -n $(NAMESPACE_APPS) -o wide

logs: ## Tail logs for a service: make logs SVC=order-service
	@[ -n "$(SVC)" ] || { \
	  echo "Usage: make logs SVC=<order-service|inventory-service|recommendation-agent>"; \
	  exit 1; \
	}
	$(KC) logs -n $(NAMESPACE_APPS) -l app=$(SVC) --follow --tail=100

# ── Traffic generation ─────────────────────────────────────────────────────────
seed: ## Send 10 orders + 1 recommendation to generate traces, logs, metrics
	@command -v jq >/dev/null 2>&1 || echo "$(YELLOW)jq not found — output won't be pretty-printed$(RESET)"
	@echo "→ Creating 10 orders  (order-service → inventory-service → recommendation-agent)..."
	@for i in $$(seq 1 10); do \
	  curl -s -X POST http://localhost:8080/orders \
	    -H "Content-Type: application/json" \
	    -d "{\"product_id\":\"PROD-$$i\",\"quantity\":$$i,\"user_id\":\"user-$$((i % 3 + 1))\"}" \
	    | (command -v jq >/dev/null && jq . || cat); \
	  sleep 0.3; \
	done
	@echo ""
	@echo "→ Calling recommendation-agent directly..."
	@curl -s -X POST http://localhost:8082/recommendations \
	  -H "Content-Type: application/json" \
	  -d '{"product_id":"PROD-1","user_id":"user-1"}' \
	  | (command -v jq >/dev/null && jq . || cat)
	@echo ""
	@echo "→ Seeding one error trace (PROD-0 triggers ValueError in recommendation-agent)..."
	@curl -s -X POST http://localhost:8080/orders \
	  -H "Content-Type: application/json" \
	  -d '{"product_id":"PROD-0","quantity":1,"user_id":"user-1"}' \
	  | (command -v jq >/dev/null && jq . || cat)
	@echo ""
	@echo "$(GREEN)✓ Traffic sent$(RESET)"
	@echo "  Grafana Explore → Loki:  {namespace=\"apps\"}"
	@echo "  Grafana Explore → Tempo: service name = order-service"

# ── Cleanup ────────────────────────────────────────────────────────────────────
clean: undeploy infra-down ## Remove services + observability stack (keep cluster)
	@$(KC) delete -f infra/namespaces.yaml 2>/dev/null || true
	@echo "$(GREEN)✓ Clean complete (cluster '$(PROFILE)' still running)$(RESET)"

destroy: clean ## Delete the Minikube cluster entirely
	minikube delete -p $(PROFILE)
	@rm -f $(KUBECONFIG_FILE)
	@echo "$(GREEN)✓ Cluster '$(PROFILE)' deleted$(RESET)"
