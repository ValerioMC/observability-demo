#!/usr/bin/env bash
set -euo pipefail

BOLD='\033[1m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
RESET='\033[0m'

ok()   { echo -e "  ${GREEN}✓${RESET} $1"; }
warn() { echo -e "  ${YELLOW}⚠${RESET}  $1"; }
fail() { echo -e "  ${RED}✗${RESET} $1"; FAILED=1; }

FAILED=0

echo ""
echo -e "${BOLD}Checking required tools${RESET}"
echo "────────────────────────────────"

check_tool() {
  local tool=$1
  local min_version=${2:-""}
  if command -v "$tool" >/dev/null 2>&1; then
    local version
    version=$("$tool" version 2>/dev/null | head -1 || echo "unknown")
    ok "$tool  ($version)"
  else
    fail "$tool  not found — install it first"
  fi
}

check_tool minikube
check_tool kubectl
check_tool helm
check_tool docker
command -v jq >/dev/null 2>&1 && ok "jq  ($(jq --version))" || warn "jq  not found — output from 'make seed' won't be pretty-printed"
command -v curl >/dev/null 2>&1 && ok "curl" || fail "curl  not found"

echo ""
echo -e "${BOLD}Checking Minikube cluster${RESET}"
echo "────────────────────────────────"
if minikube status -p observability-demo 2>/dev/null | grep -q "Running"; then
  ok "Cluster 'observability-demo' is running"
  CPUS=$(minikube -p observability-demo ssh "nproc" 2>/dev/null || echo "?")
  MEM=$(minikube -p observability-demo ssh "free -m | awk '/Mem:/{print \$2}'" 2>/dev/null || echo "?")
  echo "    CPUs: $CPUS  |  Memory: ${MEM} MB"
  if [[ "$MEM" != "?" ]] && [[ "$MEM" -lt 6000 ]]; then
    warn "Cluster has less than 6 GB RAM — LGTM stack may be slow or OOM-killed"
  fi
else
  warn "Cluster 'observability-demo' is not running — run: make cluster-start"
fi

echo ""
if [[ $FAILED -eq 1 ]]; then
  echo -e "${RED}Some required tools are missing. Fix them before running 'make all'.${RESET}"
  exit 1
else
  echo -e "${GREEN}All required tools are present.${RESET}"
fi
echo ""
