#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# install-gateway-routes.sh
#
# Phase 2: deploys the Rails app overlay (which includes both the
# existing Ingress and the new HTTPRoute) side by side.
#
# This script:
#   1. Applies the dev overlay via kustomize (Deployment, Service,
#      HPA, ConfigMap, Secret, Ingress, HTTPRoute)
#   2. Waits for the HTTPRoute to be Accepted by the Gateway
#
# Prerequisites:
#   - Gateway API infrastructure installed (install-gateway-api.sh)
#   - secrets.env configured in overlays/dev/
#   - kubectl pointing to a target cluster
# ------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"

OVERLAY="overlays/dev"
NAMESPACE="rails-app"
GATEWAY_NS="gateway-system"

# ----------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------
echo "🔍 Checking prerequisites..."

for cmd in kubectl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "❌  Required tool '$cmd' not found."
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

if [ ! -f "${REPO_ROOT}/${OVERLAY}/secrets.env" ]; then
  if [ -f "${REPO_ROOT}/${OVERLAY}/secrets.env.example" ]; then
    echo "📄  ${OVERLAY}/secrets.env not found — creating from template..."
    cp "${REPO_ROOT}/${OVERLAY}/secrets.env.example" "${REPO_ROOT}/${OVERLAY}/secrets.env"
    echo "⚠️   WARNING: secrets.env was created with placeholder values."
    echo "    For production, edit ${OVERLAY}/secrets.env with real secrets."
    echo "    This file is gitignored and will not be committed."
  else
    echo "❌  ${OVERLAY}/secrets.env.example not found either."
    echo "    Create ${OVERLAY}/secrets.env manually with:"
    echo "      SECRET_KEY_BASE=<your-random-key>"
    echo "      POSTGRES_PASSWORD=<your-postgres-password>"
    exit 1
  fi
fi

echo "✅  All prerequisites met."

# ----------------------------------------------------------
# Apply the overlay
# ----------------------------------------------------------
echo "🚀  Deploying Rails app overlay (Ingress + HTTPRoute side by side)..."
kubectl apply -k "${REPO_ROOT}/${OVERLAY}"
echo "✅  Overlay applied."

# ----------------------------------------------------------
# Wait for the HTTPRoute to be Accepted
# ----------------------------------------------------------
echo "⏳  Waiting for HTTPRoute to be Accepted by the Gateway..."
sleep 5
for i in $(seq 1 15); do
  ROUTE_STATUS=$(kubectl get httproute rails-app -n "${NAMESPACE}" \
    -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null || echo "Unknown")

  if [ "${ROUTE_STATUS}" = "True" ]; then
    echo "✅  HTTPRoute 'rails-app' is Accepted."
    break
  fi

  if [ "$i" -lt 15 ]; then
    echo "  Attempt ${i}/15 — status: ${ROUTE_STATUS}, retrying in 3s..."
    sleep 3
  else
    echo "⚠️   HTTPRoute not Accepted after 15 attempts."
    echo "    Check with: kubectl describe httproute rails-app -n ${NAMESPACE}"
  fi
done

# ----------------------------------------------------------
# Show resources
# ----------------------------------------------------------
echo ""
echo "📋  Resources in namespace '${NAMESPACE}':"
kubectl get ingress,httproute -n "${NAMESPACE}"

echo ""
echo "── Phase 2 Complete ──"
echo "  Both Ingress and HTTPRoute are deployed."
echo "  Next: run test-gateway-routes.sh to verify end-to-end routing."
echo "──"
