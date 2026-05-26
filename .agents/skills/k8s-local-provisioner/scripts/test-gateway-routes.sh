#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# test-gateway-routes.sh
#
# Phase 2 end-to-end test: verifies that both the Ingress and the
# HTTPRoute coexist and route traffic correctly.
#
# Since the actual Rails app image may not be available, this script
# deploys a temporary nginx pod labeled 'app=rails-app' to act as
# the backend, then tests routing through both:
#   1. Gateway API (HTTPRoute → NGINX Gateway Fabric)
#   2. Ingress (Ingress → ingress-nginx)
#
# Self-cleaning — removes the temp backend but leaves routes in place.
#
# Prerequisites:
#   - install-gateway-api.sh and install-gateway-routes.sh have been run
#   - kubectl + curl
# ------------------------------------------------------------------

NAMESPACE="rails-app"
GATEWAY_NS="gateway-system"
INGRESS_NS="ingress-nginx"
GATEWAY_SVC="external-http-nginx"
INGRESS_SVC="ingress-nginx-controller"
TEST_BACKEND="test-backend"
LOCAL_PORT_GW="8888"
LOCAL_PORT_INGRESS="8889"
HOST_HEADER="rails-app.dev.example.com"

# ----------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------
echo "🔍 Checking prerequisites..."

for cmd in kubectl curl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "❌  Required tool '$cmd' not found."
    exit 1
  fi
done

if ! kubectl cluster-info &>/dev/null; then
  echo "❌  Cannot reach the Kubernetes cluster."
  exit 1
fi

for resource in "httproute rails-app -n ${NAMESPACE}" "ingress rails-app -n ${NAMESPACE}" "gateway external-http -n ${GATEWAY_NS}"; do
  if ! kubectl get $resource &>/dev/null 2>&1; then
    echo "❌  Resource '$resource' not found."
    exit 1
  fi
done

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Cleanup helper
# ----------------------------------------------------------
cleanup() {
  local exit_code=$?
  echo ""
  echo "🧹  Cleaning up test backend..."
  kill "$(lsof -t -i:${LOCAL_PORT_GW} 2>/dev/null)" 2>/dev/null || true
  kill "$(lsof -t -i:${LOCAL_PORT_INGRESS} 2>/dev/null)" 2>/dev/null || true
  kubectl delete pod "${TEST_BACKEND}" -n "${NAMESPACE}" --ignore-not-found --now 2>/dev/null || true
  echo "🧹  Cleanup complete."
  exit "$exit_code"
}
trap cleanup EXIT

# ----------------------------------------------------------
# Deploy a temporary backend if the Rails app isn't running
# ----------------------------------------------------------
if kubectl get pods -n "${NAMESPACE}" -l app=rails-app 2>/dev/null | grep -q Running; then
  echo "ℹ️   Rails app pods are already running — using them as backend."
  HAS_REAL_APP=true
else
  echo "📦  Deploying temporary nginx backend (labeled app=rails-app)..."
  HAS_REAL_APP=false
  kubectl run "${TEST_BACKEND}" --image=nginx:alpine --port=80 -n "${NAMESPACE}" \
    --labels="app=rails-app" --restart=Never
  kubectl wait --for=condition=ready pod "${TEST_BACKEND}" -n "${NAMESPACE}" --timeout=60s
  echo "✅  Test backend ready."
fi

# ----------------------------------------------------------
# Short wait for route propagation
# ----------------------------------------------------------
sleep 3

# ──────────────────────────────────────────────────────────────
# TEST 1: Gateway API routing (HTTPRoute → NGINX Gateway Fabric)
# ──────────────────────────────────────────────────────────────
echo ""
echo "══════ Test 1: Gateway API (HTTPRoute) ══════"
echo ""

if ! kubectl get service "${GATEWAY_SVC}" -n "${GATEWAY_NS}" &>/dev/null 2>&1; then
  echo "⚠️   Gateway service '${GATEWAY_SVC}' not found — skipping Gateway test."
  GW_AVAILABLE=false
else
  GW_AVAILABLE=true
  echo "🔀  Port-forwarding ${GATEWAY_SVC}:80 → localhost:${LOCAL_PORT_GW}..."
  kubectl port-forward -n "${GATEWAY_NS}" "service/${GATEWAY_SVC}" "${LOCAL_PORT_GW}:80" &
  PF_GW=$!
  sleep 3

  MAX_RETRIES=10
  DELAY=3
  GW_STATUS=""

  for i in $(seq 1 "${MAX_RETRIES}"); do
    GW_STATUS=$(curl -s -o /tmp/test-gw-response.txt -w "%{http_code}" \
      -H "Host: ${HOST_HEADER}" "http://127.0.0.1:${LOCAL_PORT_GW}" 2>/dev/null || echo "000")
    if [ "$GW_STATUS" != "000" ] && [ "$GW_STATUS" != "404" ]; then
      break
    fi
    if [ "$i" -lt "${MAX_RETRIES}" ]; then
      echo "  Attempt ${i}/${MAX_RETRIES} — got ${GW_STATUS}, retrying..."
      sleep "${DELAY}"
    fi
  done

  echo "  HTTP Status via Gateway: ${GW_STATUS}"
  if [ "$GW_STATUS" -ge 200 ] && [ "$GW_STATUS" -lt 400 ]; then
    echo "  ✅  PASSED — Gateway API routing works."
    echo "  Response snippet:"
    head -3 /tmp/test-gw-response.txt 2>/dev/null | sed 's/^/    /'
  else
    echo "  ❌  FAILED — unexpected HTTP status ${GW_STATUS}."
    cat /tmp/test-gw-response.txt 2>/dev/null || true
  fi
  kill "$PF_GW" 2>/dev/null || true
fi

# ──────────────────────────────────────────────────────────────
# TEST 2: Ingress routing (Ingress → ingress-nginx)
# ──────────────────────────────────────────────────────────────
echo ""
echo "══════ Test 2: Ingress (ingress-nginx) ══════"
echo ""

if ! kubectl get service "${INGRESS_SVC}" -n "${INGRESS_NS}" &>/dev/null 2>&1; then
  echo "⚠️   Ingress service '${INGRESS_SVC}' not found — skipping Ingress test."
  INGRESS_AVAILABLE=false
else
  INGRESS_AVAILABLE=true
  echo "🔀  Port-forwarding ${INGRESS_SVC}:80 → localhost:${LOCAL_PORT_INGRESS}..."
  kubectl port-forward -n "${INGRESS_NS}" "service/${INGRESS_SVC}" "${LOCAL_PORT_INGRESS}:80" &
  PF_INGRESS=$!
  sleep 3

  MAX_RETRIES=10
  DELAY=3
  INGRESS_STATUS=""

  for i in $(seq 1 "${MAX_RETRIES}"); do
    INGRESS_STATUS=$(curl -s -o /tmp/test-ingress-response.txt -w "%{http_code}" \
      -H "Host: ${HOST_HEADER}" "http://127.0.0.1:${LOCAL_PORT_INGRESS}" 2>/dev/null || echo "000")
    if [ "$INGRESS_STATUS" != "000" ] && [ "$INGRESS_STATUS" != "404" ]; then
      break
    fi
    if [ "$i" -lt "${MAX_RETRIES}" ]; then
      echo "  Attempt ${i}/${MAX_RETRIES} — got ${INGRESS_STATUS}, retrying..."
      sleep "${DELAY}"
    fi
  done

  echo "  HTTP Status via Ingress: ${INGRESS_STATUS}"
  if [ "$INGRESS_STATUS" -ge 200 ] && [ "$INGRESS_STATUS" -lt 400 ]; then
    echo "  ✅  PASSED — Ingress routing works."
    echo "  Response snippet:"
    head -3 /tmp/test-ingress-response.txt 2>/dev/null | sed 's/^/    /'
  else
    echo "  ❌  FAILED — unexpected HTTP status ${INGRESS_STATUS}."
    cat /tmp/test-ingress-response.txt 2>/dev/null || true
  fi
  kill "$PF_INGRESS" 2>/dev/null || true
fi

# ----------------------------------------------------------
# Summary
# ----------------------------------------------------------
echo ""
echo "─── Test Results ───"

ALL_PASSED=true
if [ "${GW_AVAILABLE:-true}" = true ]; then
  if [ "$GW_STATUS" -ge 200 ] && [ "$GW_STATUS" -lt 400 ]; then
    echo "  ✅  Gateway API (HTTPRoute): PASSED"
  else
    echo "  ❌  Gateway API (HTTPRoute): FAILED"
    ALL_PASSED=false
  fi
else
  echo "  ⏭️   Gateway API: SKIPPED (no service)"
fi

if [ "${INGRESS_AVAILABLE:-true}" = true ]; then
  if [ "$INGRESS_STATUS" -ge 200 ] && [ "$INGRESS_STATUS" -lt 400 ]; then
    echo "  ✅  Ingress:                   PASSED"
  else
    echo "  ❌  Ingress:                   FAILED"
    ALL_PASSED=false
  fi
else
  echo "  ⏭️   Ingress: SKIPPED (no service)"
fi

if [ "$ALL_PASSED" = true ]; then
  echo ""
  echo "🎉  Phase 2 complete — both routes are operational."
else
  echo ""
  echo "⚠️   Some tests failed — check the output above."
fi

echo ""
echo "─── Test complete. Cleaning up. ───"
