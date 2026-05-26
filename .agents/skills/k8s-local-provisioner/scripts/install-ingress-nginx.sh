#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# install-ingress-nginx.sh
#
# Installs the ingress-nginx controller via Helm into the
# ingress-nginx namespace (separate from application namespaces).
#
# Idempotent — safe to run multiple times.
#
# Prerequisites:
#   - helm
#   - kubectl pointing to a target cluster
# ------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="ingress-nginx"
RELEASE_NAME="ingress-nginx"
CHART_REPO_NAME="ingress-nginx"
CHART_REPO_URL="https://kubernetes.github.io/ingress-nginx"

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

# Ensure we can reach the cluster
if ! kubectl cluster-info &>/dev/null; then
  echo "❌  Cannot reach the Kubernetes cluster. Check your kubeconfig."
  exit 1
fi

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Add / update Helm repository
# ----------------------------------------------------------
echo "📦  Adding/updating Helm repository '${CHART_REPO_NAME}'..."
if ! helm repo list -o yaml 2>/dev/null | grep -q "name: ${CHART_REPO_NAME}$"; then
  helm repo add "${CHART_REPO_NAME}" "${CHART_REPO_URL}"
fi
helm repo update "${CHART_REPO_NAME}" 2>/dev/null

echo "✅  Helm repository ready."

# ----------------------------------------------------------
# Create namespace if missing
# ----------------------------------------------------------
if ! kubectl get namespace "${NAMESPACE}" &>/dev/null; then
  echo "📁  Creating namespace '${NAMESPACE}'..."
  kubectl create namespace "${NAMESPACE}"
  echo "✅  Namespace '${NAMESPACE}' created."
else
  echo "ℹ️   Namespace '${NAMESPACE}' already exists."
fi

# ----------------------------------------------------------
# Install / upgrade the chart
# ----------------------------------------------------------
echo "🚀  Installing/upgrading ingress-nginx controller..."

helm upgrade --install "${RELEASE_NAME}" "${CHART_REPO_NAME}/${RELEASE_NAME}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  --wait \
  --timeout 5m \
  --set controller.service.type=NodePort

echo "✅  ingress-nginx controller installed."

# ----------------------------------------------------------
# Wait for the controller pod to be ready
# ----------------------------------------------------------
echo "⏳  Waiting for controller pod to be ready..."
kubectl wait --namespace "${NAMESPACE}" \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=120s

echo "✅  ingress-nginx controller is ready."
echo "──"
echo "  Namespace:        ${NAMESPACE}"
echo "  Release:          ${RELEASE_NAME}"
echo ""
echo "  To verify:        kubectl get all -n ${NAMESPACE}"
echo "  To uninstall:     helm uninstall ${RELEASE_NAME} --namespace ${NAMESPACE}"
echo "──"
