#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# install-gateway-api.sh
#
# Installs the NGINX Gateway Fabric and the cluster infrastructure
# resources (Gateway, ReferenceGrant) for Gateway API based ingress.
#
# Phase 1 of the Gateway API migration plan:
#   1. Install Gateway API CRDs (prerequisite for the chart)
#   2. Install NGINX Gateway Fabric controller via Helm (OCI chart)
#      — Chart auto-creates a default GatewayClass named 'nginx'
#   3. Create gateway-system namespace
#   4. Apply Gateway (infrastructure-owned, references the chart's
#      auto-created GatewayClass named 'nginx')
#   5. Apply ReferenceGrant (for cross-namespace TLS)
#
# Idempotent — safe to run multiple times.
#
# Prerequisites:
#   - helm
#   - kubectl pointing to a target cluster
#   - The ingress-nginx controller is optional but can coexist
# ------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"

NAMESPACE="nginx-gateway"        # controller lives here
GATEWAY_NS="gateway-system"      # Gateway resource lives here
RELEASE_NAME="ngf"
CHART="oci://ghcr.io/nginx/charts/nginx-gateway-fabric"

# ----------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------
echo "🔍 Checking prerequisites..."

for cmd in helm kubectl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "❌  Required tool '$cmd' not found. Install it first."
    exit 1
  fi
done

if ! kubectl cluster-info &>/dev/null; then
  echo "❌  Cannot reach the Kubernetes cluster. Check your kubeconfig."
  exit 1
fi

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Install Gateway API CRDs (prerequisite for the chart)
# ----------------------------------------------------------
GATEWAY_API_VERSION="v1.5.1"
echo "📦  Installing Gateway API CRDs (${GATEWAY_API_VERSION})..."
if kubectl get crd gatewayclasses.gateway.networking.k8s.io &>/dev/null; then
  echo "ℹ️   Gateway API CRDs already present — updating..."
fi
kubectl apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml" 2>&1
echo "✅  Gateway API CRDs ready."

# ----------------------------------------------------------
# Install / upgrade the NGINX Gateway Fabric chart
# ----------------------------------------------------------
echo "🚀  Installing/upgrading NGINX Gateway Fabric controller..."

helm upgrade --install "${RELEASE_NAME}" "${CHART}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  --wait \
  --timeout 5m \
  --set nginx.service.type=NodePort

echo "✅  NGINX Gateway Fabric controller installed."

# ----------------------------------------------------------
# Wait for the controller deployment to be ready
# ----------------------------------------------------------
echo "⏳  Waiting for controller deployment to be ready..."
kubectl wait --namespace "${NAMESPACE}" \
  --for=condition=available deployment \
  --selector=app.kubernetes.io/instance="${RELEASE_NAME}" \
  --timeout=120s 2>/dev/null \
  || kubectl wait --namespace "${NAMESPACE}" \
     --for=condition=available deployment \
     -l "app.kubernetes.io/name=nginx-gateway-fabric" \
     --timeout=120s

echo "✅  Controller deployment is ready."

# ----------------------------------------------------------
# Show the auto-created GatewayClass
# ----------------------------------------------------------
echo ""
echo "📋  Auto-created GatewayClass (from chart):"
kubectl get gatewayclass nginx 2>/dev/null \
  && echo "" \
  || echo "  (not found — may use a different name)"

# ----------------------------------------------------------
# Create the gateway-system namespace (for Gateway resources)
# ----------------------------------------------------------
if ! kubectl get namespace "${GATEWAY_NS}" &>/dev/null; then
  echo "📁  Creating namespace '${GATEWAY_NS}'..."
  kubectl create namespace "${GATEWAY_NS}"
  echo "✅  Namespace '${GATEWAY_NS}' created."
else
  echo "ℹ️   Namespace '${GATEWAY_NS}' already exists."
fi

# ----------------------------------------------------------
# Apply Gateway
# ----------------------------------------------------------
echo "🌐  Applying Gateway..."
if [ -f "${REPO_ROOT}/gateway/gateway.yaml" ]; then
  kubectl apply -f "${REPO_ROOT}/gateway/gateway.yaml"
  echo "✅  Gateway applied."
else
  echo "⚠️   gateway/gateway.yaml not found — skipping."
fi

# ----------------------------------------------------------
# Apply ReferenceGrant (for cross-namespace TLS secret refs)
# ----------------------------------------------------------
echo "🔗  Applying ReferenceGrant..."
if [ -f "${REPO_ROOT}/gateway/referencegrant.yaml" ]; then
  kubectl apply -f "${REPO_ROOT}/gateway/referencegrant.yaml"
  echo "✅  ReferenceGrant applied."
else
  echo "⚠️   gateway/referencegrant.yaml not found — skipping."
fi

# ----------------------------------------------------------
# Verify the Gateway is accepted
# ----------------------------------------------------------
echo ""
echo "⏳  Waiting for Gateway to be accepted..."
sleep 5
GATEWAY_STATUS=$(kubectl get gateway external-http -n "${GATEWAY_NS}" \
  -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2>/dev/null || echo "Unknown")

if [ "${GATEWAY_STATUS}" = "True" ]; then
  echo "✅  Gateway 'external-http' is Accepted."
else
  echo "⚠️   Gateway status: ${GATEWAY_STATUS}. Check with:"
  echo "    kubectl describe gateway external-http -n ${GATEWAY_NS}"
fi

# ----------------------------------------------------------
# Summary
# ----------------------------------------------------------
echo ""
echo "── Phase 1 Complete ──"
echo "  Controller namespace: ${NAMESPACE}"
echo "  Gateway namespace:    ${GATEWAY_NS}"
echo "  Gateway name:         external-http"
echo "  GatewayClass:         nginx   (auto-created by the Helm chart)"
echo ""
echo "  To verify:            kubectl get all -n ${NAMESPACE}"
echo "  To check Gateway:     kubectl describe gateway external-http -n ${GATEWAY_NS}"
echo "  To install routes:    kubectl apply -k overlays/dev/"
echo "  To uninstall:         helm uninstall ${RELEASE_NAME} --namespace ${NAMESPACE}"
echo "──"
