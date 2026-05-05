#!/usr/bin/env bash
# Start all port-forwards targeting the observability-demo cluster explicitly.
#
# Uses --context=observability-demo on every kubectl command so this script is
# safe to run even if a different cluster is active in ~/.kube/config.
#
# Alternatively, source the isolated kubeconfig first:
#   export KUBECONFIG=~/.kube/observability-demo.yaml
#   bash scripts/port-forward.sh
#
set -euo pipefail

PROFILE=observability-demo
KC="kubectl --context=${PROFILE}"

BOLD='\033[1m'
CYAN='\033[36m'
GREEN='\033[32m'
YELLOW='\033[33m'
RESET='\033[0m'

cleanup() {
  echo ""
  echo "→ Stopping port-forwards..."
  kill "${PIDS[@]}" 2>/dev/null || true
  echo "Done."
}
trap cleanup INT TERM

PIDS=()

fwd() {
  local ns=$1 svc=$2 local_port=$3 remote_port=$4 label=$5
  ${KC} port-forward -n "$ns" "svc/$svc" "${local_port}:${remote_port}" \
    >/tmp/pf-${svc}.log 2>&1 &
  PIDS+=($!)
  printf "  ${CYAN}http://localhost:%-6s${RESET}  →  %-38s" "${local_port}" "${label}"
  sleep 0.4
  if kill -0 "${PIDS[-1]}" 2>/dev/null; then
    echo -e "${GREEN}✓${RESET}"
  else
    echo -e "${YELLOW}⚠ failed (pod not ready yet?)${RESET}"
  fi
}

echo ""
echo -e "${BOLD}Port-forwards — cluster: ${PROFILE}${RESET}"
echo "──────────────────────────────────────────────────────────────"

fwd observability "kube-prometheus-stack-grafana"      3000 80   "Grafana            (admin / admin)"
fwd observability "kube-prometheus-stack-prometheus"   9090 9090 "Prometheus"
fwd observability "tempo"                              3200 3200 "Tempo HTTP"
fwd apps          "order-service"                      8080 8080 "order-service"
fwd apps          "inventory-service"                  8081 8081 "inventory-service"
fwd apps          "recommendation-agent"               8082 8082 "recommendation-agent"

echo "──────────────────────────────────────────────────────────────"
echo ""
echo -e "${BOLD}Quick links${RESET}"
echo -e "  Grafana           ${CYAN}http://localhost:3000${RESET}  (admin / admin)"
echo -e "  Explore → Loki    ${CYAN}http://localhost:3000/explore${RESET}  datasource: Loki"
echo -e "  Explore → Tempo   ${CYAN}http://localhost:3000/explore${RESET}  datasource: Tempo"
echo -e "  Prometheus        ${CYAN}http://localhost:9090/targets${RESET}"
echo -e "  order-service     ${CYAN}http://localhost:8080/orders${RESET}"
echo -e "  inventory         ${CYAN}http://localhost:8081/inventory${RESET}"
echo -e "  recommendations   ${CYAN}http://localhost:8082/recommendations${RESET}"
echo ""
echo -e "${BOLD}k9s (open in another terminal)${RESET}"
echo -e "  k9s --context ${PROFILE}"
echo -e "  k9s --kubeconfig ~/.kube/${PROFILE}.yaml"
echo ""
echo "Press Ctrl+C to stop all forwards."
echo ""

wait
