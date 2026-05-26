#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# test-postgresql.sh
#
# Validates that PostgreSQL (bitnami/postgresql) is running and
# reachable inside the cluster.
#
# Tests performed:
#   1. Namespace and Helm release exist
#   2. Secret with POSTGRES_PASSWORD exists and is non-empty
#   3. Primary pod is Running and ready
#   4. psql can connect and execute a query (SELECT 1)
#
# No resources are created or modified — purely diagnostic.
#
# Prerequisites:
#   - kubectl pointing to a target cluster
#   - PostgreSQL installed in the postgresql namespace
# ------------------------------------------------------------------

NAMESPACE="postgresql"
RELEASE_NAME="postgresql"
SECRET_NAME="postgresql-secrets"
SECRET_KEY="POSTGRES_PASSWORD"
STATEFULSET_NAME="postgresql"
POD_SELECTOR="app.kubernetes.io/component=primary"
TEST_QUERY="SELECT 1 AS test;"

# ----------------------------------------------------------
# Pre-flight checks
# ----------------------------------------------------------
echo "🔍 Checking prerequisites..."

for cmd in kubectl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "❌  Required tool '$cmd' not found. Install it first."
    exit 1
  fi
done

if ! kubectl cluster-info &>/dev/null; then
  echo "❌  Cannot reach the Kubernetes cluster. Check your kubeconfig."
  exit 1
fi

echo "✅  Prerequisites met."

# ----------------------------------------------------------
# Test 1: Namespace and Helm release exist
# ----------------------------------------------------------
echo ""
echo "─── Test 1/4: Namespace and release ───"

if ! kubectl get namespace "${NAMESPACE}" &>/dev/null; then
  echo "  ❌  FAILED — Namespace '${NAMESPACE}' does not exist."
  echo "      Install PostgreSQL first: install-postgresql.sh"
  exit 1
fi
echo "  ✅  Namespace '${NAMESPACE}' exists."

if ! kubectl get statefulset "${STATEFULSET_NAME}" -n "${NAMESPACE}" &>/dev/null; then
  echo "  ❌  FAILED — StatefulSet '${STATEFULSET_NAME}' not found in namespace '${NAMESPACE}'."
  echo "      Is PostgreSQL installed? Run: helm list -n ${NAMESPACE}"
  exit 1
fi
echo "  ✅  StatefulSet '${STATEFULSET_NAME}' found."

# ----------------------------------------------------------
# Test 2: Secret exists and has the password key
# ----------------------------------------------------------
echo ""
echo "─── Test 2/4: Secret ───"

if ! kubectl get secret "${SECRET_NAME}" -n "${NAMESPACE}" &>/dev/null; then
  echo "  ❌  FAILED — Secret '${SECRET_NAME}' not found in namespace '${NAMESPACE}'."
  exit 1
fi
echo "  ✅  Secret '${SECRET_NAME}' exists."

PASSWORD_VALUE="$(kubectl get secret "${SECRET_NAME}" -n "${NAMESPACE}" \
  -o jsonpath="{.data.${SECRET_KEY}}" 2>/dev/null || true)"

if [ -z "${PASSWORD_VALUE}" ]; then
  echo "  ❌  FAILED — Secret '${SECRET_NAME}' does not contain key '${SECRET_KEY}'."
  exit 1
fi

DECODED_LENGTH="$(echo "${PASSWORD_VALUE}" | base64 -d | wc -c)"
if [ "${DECODED_LENGTH}" -lt 1 ]; then
  echo "  ❌  FAILED — Key '${SECRET_KEY}' in secret '${SECRET_NAME}' is empty."
  exit 1
fi
echo "  ✅  Key '${SECRET_KEY}' is present and non-empty (${DECODED_LENGTH} chars)."

# ----------------------------------------------------------
# Test 3: Primary pod is Running and ready
# ----------------------------------------------------------
echo ""
echo "─── Test 3/4: Primary pod ───"

PRIMARY_POD="$(kubectl get pod -n "${NAMESPACE}" -l "${POD_SELECTOR}" \
  -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [ -z "${PRIMARY_POD}" ]; then
  echo "  ❌  FAILED — No pod found with selector '${POD_SELECTOR}'."
  exit 1
fi
echo "  ✅  Primary pod found: ${PRIMARY_POD}"

POD_STATUS="$(kubectl get pod "${PRIMARY_POD}" -n "${NAMESPACE}" -o jsonpath='{.status.phase}')"
if [ "${POD_STATUS}" != "Running" ]; then
  echo "  ❌  FAILED — Pod '${PRIMARY_POD}' is ${POD_STATUS}, expected Running."
  exit 1
fi
echo "  ✅  Pod status: ${POD_STATUS}"

READY_COUNT="$(kubectl get pod "${PRIMARY_POD}" -n "${NAMESPACE}" \
  -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null || echo "false")"
if [ "${READY_COUNT}" != "true" ]; then
  echo "  ❌  FAILED — Pod '${PRIMARY_POD}' containers are not ready."
  kubectl get pod "${PRIMARY_POD}" -n "${NAMESPACE}"
  exit 1
fi
echo "  ✅  Containers ready."

# ----------------------------------------------------------
# Test 4: psql connection and query execution
# ----------------------------------------------------------
echo ""
echo "─── Test 4/4: Database connectivity ───"

echo "  Running query: ${TEST_QUERY}"

QUERY_OUTPUT="$(kubectl exec "${PRIMARY_POD}" -n "${NAMESPACE}" -- bash -c \
  'PGPASSWORD=$(cat /opt/bitnami/postgresql/secrets/POSTGRES_PASSWORD) \
   psql --host postgresql -d rails-app -U rails-app -c "SELECT 1 AS test;"' 2>&1)" || true

if echo "${QUERY_OUTPUT}" | grep -qEi "could not translate host name|connection refused|could not connect|fatal"; then
  echo "  ❌  FAILED — Connection or query error:"
  echo "${QUERY_OUTPUT}" | sed 's/^/    /'
  exit 1
fi

if echo "${QUERY_OUTPUT}" | grep -q "1 row\|(1 row)"; then
  echo "  ✅  Query succeeded — database is reachable and responsive."
  echo ""
  echo "  Query result:"
  echo "${QUERY_OUTPUT}" | sed 's/^/    /'
else
  echo "  ❌  FAILED — Unexpected query output:"
  echo "${QUERY_OUTPUT}" | sed 's/^/    /'
  exit 1
fi

# ----------------------------------------------------------
# All tests passed
# ----------------------------------------------------------
echo ""
echo "─── All 4 tests passed. PostgreSQL is healthy. ───"
echo "  Namespace:     ${NAMESPACE}"
echo "  Primary pod:   ${PRIMARY_POD}"
echo "  Database:      rails-app"
echo "  User:          rails-app"
echo "  Host:          postgresql.${NAMESPACE}.svc.cluster.local:5432"
echo ""
echo "  To connect from another pod in the cluster:"
echo "    psql postgresql://rails-app:PASSWORD@postgresql.${NAMESPACE}.svc.cluster.local:5432/rails-app"
echo "──"
