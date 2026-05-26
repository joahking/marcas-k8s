#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# test-ingress-nginx.sh
#
# Deploys a minimal nginx pod + service + ingress, then curls it
# through the ingress-nginx controller to verify end-to-end routing.
#
# Idempotent — cleans up test resources on success or failure.
#
# Prerequisites:
#   - kubectl pointing to a target cluster
#   - ingress-nginx controller installed and running in ingress-nginx namespace
# ------------------------------------------------------------------

NAMESPACE="ingress-nginx"
TEST_APP="test-ingress-verify"
LOCAL_PORT="8888"
HOST_HEADER="test.local"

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

if ! kubectl get namespace "${NAMESPACE}" &>/dev/null; then
  echo "❌  Namespace '${NAMESPACE}' does not exist. Install ingress-nginx first."
  exit 1
fi

if ! kubectl get pods -n "${NAMESPACE}" -l app.kubernetes.io/component=controller 2>/dev/null | grep -q Running; then
  echo "❌  ingress-nginx controller pod is not Running in '${NAMESPACE}'. Install ingress-nginx first."
  exit 1
fi

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Cleanup helper (always runs on exit)
# ----------------------------------------------------------
cleanup() {
  local exit_code=$?
  echo ""
  echo "🧹  Cleaning up test resources..."
  # Kill any lingering port-forward on our port
  kill "$(lsof -t -i:${LOCAL_PORT} 2>/dev/null)" 2>/dev/null || true
  kubectl delete ingress "${TEST_APP}" -n "${NAMESPACE}" --ignore-not-found --now 2>/dev/null || true
  kubectl delete service "${TEST_APP}" -n "${NAMESPACE}" --ignore-not-found --now 2>/dev/null || true
  kubectl delete pod "${TEST_APP}" -n "${NAMESPACE}" --ignore-not-found --now 2>/dev/null || true
  echo "🧹  Cleanup complete."
  exit "$exit_code"
}
trap cleanup EXIT

# ----------------------------------------------------------
# Deploy test pod
# ----------------------------------------------------------
echo "📦  Deploying test nginx pod..."
kubectl run "${TEST_APP}" --image=nginx:alpine --port=80 -n "${NAMESPACE}" --restart=Never

echo "⏳  Waiting for pod to be ready..."
kubectl wait --for=condition=ready pod "${TEST_APP}" -n "${NAMESPACE}" --timeout=60s
echo "✅  Pod ready."

# ----------------------------------------------------------
# Expose as ClusterIP service
# ----------------------------------------------------------
echo "🔌  Creating ClusterIP service..."
kubectl expose pod "${TEST_APP}" --name="${TEST_APP}" --port=80 --target-port=80 -n "${NAMESPACE}"
echo "✅  Service created."

# ----------------------------------------------------------
# Create ingress
# ----------------------------------------------------------
echo "🌐  Creating ingress with host '${HOST_HEADER}'..."
kubectl apply -f - -n "${NAMESPACE}" <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ${TEST_APP}
spec:
  ingressClassName: nginx
  rules:
    - host: ${HOST_HEADER}
      http:
        paths:
          - pathType: Prefix
            path: /
            backend:
              service:
                name: ${TEST_APP}
                port:
                  number: 80
EOF
echo "✅  Ingress created."

# ----------------------------------------------------------
# Port-forward to the ingress controller service
# ----------------------------------------------------------
echo "🔀  Starting port-forward (${LOCAL_PORT} → 80)..."
kubectl port-forward -n "${NAMESPACE}" service/ingress-nginx-controller "${LOCAL_PORT}:80" &
PF_PID=$!
sleep 3

# ----------------------------------------------------------
# Curl the ingress (with retries for eventual consistency)
# ----------------------------------------------------------
echo ""
echo "─── Test result ───"

MAX_RETRIES=10
DELAY=3
HTTP_STATUS=""

for i in $(seq 1 "${MAX_RETRIES}"); do
  HTTP_STATUS=$(curl -s -o /tmp/test-ingress-response.txt -w "%{http_code}" \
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
  echo "  ❌  FAILED — connection refused. Is ingress-nginx running?"
  cat /tmp/test-ingress-response.txt 2>/dev/null || true
  kill "$PF_PID" 2>/dev/null || true
  exit 1
fi

if [ "$HTTP_STATUS" -ge 200 ] && [ "$HTTP_STATUS" -lt 400 ]; then
  echo "  ✅  PASSED — ingress-nginx is routing traffic correctly."
  echo ""
  echo "  Response snippet:"
  head -5 /tmp/test-ingress-response.txt 2>/dev/null | sed 's/^/    /'
else
  echo "  ❌  FAILED — unexpected HTTP status ${HTTP_STATUS}."
  cat /tmp/test-ingress-response.txt 2>/dev/null || true
  kill "$PF_PID" 2>/dev/null || true
  exit 1
fi

kill "$PF_PID" 2>/dev/null || true

echo ""
echo "─── Test complete. Cleaning up. ───"
