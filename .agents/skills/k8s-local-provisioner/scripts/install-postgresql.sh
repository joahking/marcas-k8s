#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# install-postgresql.sh
#
# Installs bitnami/postgresql via Helm into the postgresql namespace
# (dedicated namespace, separate from application workloads).
#
# Creates the namespace and the required secret before installing.
# The POSTGRES_PASSWORD can be set via environment variable or passed
# as the first argument. If neither is provided, a random password
# is generated and printed.
#
# Idempotent — safe to run multiple times (upgrades in place).
#
# Prerequisites:
#   - helm
#   - kubectl pointing to a target cluster
# ------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Repo root relative to .agents/skills/k8s-local-provisioner/scripts/
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"

NAMESPACE="postgresql"
RELEASE_NAME="postgresql"
CHART_REPO_NAME="bitnami"
CHART_REPO_URL="https://charts.bitnami.com/bitnami"
VALUES_FILE="${REPO_ROOT}/postgres/values.yaml"
SECRET_NAME="postgresql-secrets"
SECRET_KEY="POSTGRES_PASSWORD"

# ----------------------------------------------------------
# Resolve password
# ----------------------------------------------------------
PASSWORD="${1:-${POSTGRES_PASSWORD:-}}"

if [ -z "${PASSWORD}" ]; then
  echo "🔑  No POSTGRES_PASSWORD provided. Generating a random one..."
  PASSWORD="$(openssl rand -base64 24)"
  echo "    Generated password: ${PASSWORD}"
  echo "    ℹ️  Set POSTGRES_PASSWORD env var or pass it as an argument to use a known password."
fi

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

if [ ! -f "${VALUES_FILE}" ]; then
  echo "❌  Values file not found at ${VALUES_FILE}"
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
# Create / update the secret
# ----------------------------------------------------------
echo "🔐  Ensuring secret '${SECRET_NAME}' in namespace '${NAMESPACE}'..."
if kubectl get secret "${SECRET_NAME}" -n "${NAMESPACE}" &>/dev/null; then
  echo "ℹ️   Secret '${SECRET_NAME}' already exists — updating password..."
  kubectl delete secret "${SECRET_NAME}" -n "${NAMESPACE}"
  kubectl create secret generic "${SECRET_NAME}" \
    --namespace "${NAMESPACE}" \
    --from-literal="${SECRET_KEY}=${PASSWORD}"
else
  kubectl create secret generic "${SECRET_NAME}" \
    --namespace "${NAMESPACE}" \
    --from-literal="${SECRET_KEY}=${PASSWORD}"
  echo "✅  Secret '${SECRET_NAME}' created."
fi

# ----------------------------------------------------------
# Install / upgrade the chart
# ----------------------------------------------------------
echo "🚀  Installing/upgrading PostgreSQL..."

helm upgrade --install "${RELEASE_NAME}" "${CHART_REPO_NAME}/${RELEASE_NAME}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  --wait \
  --timeout 10m \
  -f "${VALUES_FILE}"

echo "✅  PostgreSQL deployed."

# ----------------------------------------------------------
# Wait for the primary pod to be ready
# ----------------------------------------------------------
echo "⏳  Waiting for PostgreSQL primary pod to be ready..."
kubectl wait --namespace "${NAMESPACE}" \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=primary \
  --timeout=180s

echo "✅  PostgreSQL primary pod is ready."

# ----------------------------------------------------------
# Print summary
# ----------------------------------------------------------
echo "──"
echo "  Namespace:        ${NAMESPACE}"
echo "  Release:          ${RELEASE_NAME}"
echo "  Password key:     ${SECRET_KEY}"
echo "  Password secret:  ${SECRET_NAME}"
echo ""
echo "  To verify:        kubectl get all -n ${NAMESPACE}"
echo "  To connect:       kubectl run psql-client --rm -it --restart=Never \\"
echo "                    --image=bitnami/postgresql \\"
echo "                    --namespace ${NAMESPACE} -- bash"
echo "  To uninstall:     helm uninstall ${RELEASE_NAME} --namespace ${NAMESPACE}"
echo "──"

# Print password only if it was generated
if [ -n "${1:-}" ] || [ -n "${POSTGRES_PASSWORD:-}" ]; then
  echo "  Using provided password (see secret '${SECRET_NAME}' for value)."
else
  echo "  Password (generated): ${PASSWORD}"
  echo "  ⚠️  Save this password — you will need it for rails-app-secrets."
fi
echo "──"
