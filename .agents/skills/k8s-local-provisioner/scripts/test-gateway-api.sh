#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# test-gateway-api.sh
#
# Deploys a minimal nginx pod + service + HTTPRoute, then curls it
# through the NGINX Gateway Fabric to verify end-to-end Gateway API
# routing.
#
# Self-cleaning — removes test resources on success or failure.
# Does NOT remove the Gateway, GatewayClass, or controller.
#
# Prerequisites:
#   - kubectl + curl
#   - NGINX Gateway Fabric installed (run install-gateway-api.sh first)
#   - Gateway 'external-http' exists in 'gateway-system' namespace
# ------------------------------------------------------------------

APP_NS="rails-app"
GATEWAY_NS="gateway-system"
GATEWAY_SVC="external-http-nginx"   # data-plane service created by the Gateway
TEST_APP="test-gateway-verify"
LOCAL_PORT="8888"
HOST_HEADER="test-gateway.local"

# ----------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------
echo "🔍 Checking prerequisites..."

for cmd in kubectl curl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "❌  Required tool '$cmd' not found. Install it first."
    exit 1
  fi
done

if ! kubectl cluster-info &>/dev/null; then
  echo "❌  Cannot reach the Kubernetes cluster. Check your kubeconfig."
  exit 1
fi

if ! kubectl get gatewayclass nginx &>/dev/null 2>&1; then
  echo "❌  GatewayClass 'nginx' not found. Run install-gateway-api.sh first."
  exit 1
fi

if ! kubectl get gateway external-http -n "${GATEWAY_NS}" &>/dev/null 2>&1; then
  echo "❌  Gateway 'external-http' not found in '${GATEWAY_NS}'. Run install-gateway-api.sh first."
  exit 1
fi

if ! kubectl get service "${GATEWAY_SVC}" -n "${GATEWAY_NS}" &>/dev/null 2>&1; then
  echo "❌  Gateway data-plane service '${GATEWAY_SVC}' not found in '${GATEWAY_NS}'."
  echo "    Check with: kubectl get svc -n ${GATEWAY_NS}"
  exit 1
fi

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Ensure the app namespace exists (Gateway allows routes from it)
# ----------------------------------------------------------
if ! kubectl get namespace "${APP_NS}" &>/dev/null; then
  echo "📁  Creating namespace '${APP_NS}'..."
  kubectl create namespace "${APP_NS}"
fi

# ----------------------------------------------------------
# Cleanup helper (always runs on exit)
# ----------------------------------------------------------
cleanup() {
  local exit_code=$?
  echo ""
  echo "🧹  Cleaning up test resources..."
  # Kill any lingering port-forward on our port
  kill "$(lsof -t -i:${LOCAL_PORT} 2>/dev/null)" 2>/dev/null || true
  kubectl delete httproute "${TEST_APP}" -n "${APP_NS}" --ignore-not-found --now 2>/dev/null || true
  kubectl delete service "${TEST_APP}" -n "${APP_NS}" --ignore-not-found --now 2>/dev/null || true
  kubectl delete pod "${TEST_APP}" -n "${APP_NS}" --ignore-not-found --now 2>/dev/null || true
  echo "🧹  Cleanup complete."
  exit "$exit_code"
}
trap cleanup EXIT

# ----------------------------------------------------------
# Deploy test pod
# ----------------------------------------------------------
echo "📦  Deploying test nginx pod..."
kubectl run "${TEST_APP}" --image=nginx:alpine --port=80 -n "${APP_NS}" --restart=Never

echo "⏳  Waiting for pod to be ready..."
kubectl wait --for=condition=ready pod "${TEST_APP}" -n "${APP_NS}" --timeout=60s
echo "✅  Pod ready."

# ----------------------------------------------------------
# Expose as ClusterIP service
# ----------------------------------------------------------
echo "🔌  Creating ClusterIP service..."
kubectl expose pod "${TEST_APP}" --name="${TEST_APP}" --port=80 --target-port=80 -n "${APP_NS}"
echo "✅  Service created."

# ----------------------------------------------------------
# Create HTTPRoute (Gateway API equivalent of Ingress)
# ----------------------------------------------------------
echo "🌐  Creating HTTPRoute..."
kubectl apply -f - -n "${APP_NS}" <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: ${TEST_APP}
spec:
  parentRefs:
    - name: external-http
      namespace: ${GATEWAY_NS}
  hostnames:
    - ${HOST_HEADER}
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: ${TEST_APP}
          port: 80
EOF
echo "✅  HTTPRoute created."

# Brief pause for the controller to pick up the route
sleep 3

# ----------------------------------------------------------
# Verify the route was accepted
# ----------------------------------------------------------
ROUTE_STATUS=$(kubectl get httproute "${TEST_APP}" -n "${APP_NS}" \
  -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || echo "Unknown")
echo "  HTTPRoute Accepted: ${ROUTE_STATUS}"

# ----------------------------------------------------------
# Port-forward to the Gateway data-plane service
# ----------------------------------------------------------
echo "🔀  Starting port-forward (${LOCAL_PORT} → 80)..."
kubectl port-forward -n "${GATEWAY_NS}" "service/${GATEWAY_SVC}" "${LOCAL_PORT}:80" &
PF_PID=$!
sleep 3

# ----------------------------------------------------------
# Curl the gateway (with retries for eventual consistency)
# ----------------------------------------------------------
echo ""
echo "─── Test result ───"

MAX_RETRIES=15
DELAY=3
HTTP_STATUS=""

for i in $(seq 1 "${MAX_RETRIES}"); do
  HTTP_STATUS=$(curl -s -o /tmp/test-gateway-response.txt -w "%{http_code}" \
    -H "Host: ${HOST_HEADER}" "http://127.0.0.1:${LOCAL_PORT}" 2>/dev/null || echo "000")

  if [ "$HTTP_STATUS" != "000" ] && [ "$HTTP_STATUS" != "404" ]; then
    break
  fi

  if [ "$i" -lt "${MAX_RETRIES}" ]; then
    echo "  Attempt ${i}/${MAX_RETRIES} — got ${HTTP_STATUS}, retrying in ${DELAY}s..."
    sleep "${DELAY}"
  fi
done

echo "  HTTP Status: ${HTTP_STATUS}"

if [ "$HTTP_STATUS" = "000" ]; then
  echo "  ❌  FAILED — connection refused. Is the Gateway controller running?"
  cat /tmp/test-gateway-response.txt 2>/dev/null || true
  kill "$PF_PID" 2>/dev/null || true
  exit 1
fi

if [ "$HTTP_STATUS" -ge 200 ] && [ "$HTTP_STATUS" -lt 400 ]; then
  echo "  ✅  PASSED — Gateway API is routing traffic correctly."
  echo ""
  echo "  Response snippet:"
  head -5 /tmp/test-gateway-response.txt 2>/dev/null | sed 's/^/    /'
else
  echo "  ❌  FAILED — unexpected HTTP status ${HTTP_STATUS}."
  cat /tmp/test-gateway-response.txt 2>/dev/null || true
  kill "$PF_PID" 2>/dev/null || true
  exit 1
fi

kill "$PF_PID" 2>/dev/null || true

echo ""
echo "─── Test complete. Cleaning up. ───"
