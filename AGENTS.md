# ror-k8s — Agent Guide

Kustomize manifests for a Ruby on Rails app + bitnami/postgresql on Kubernetes.

## Deploy

```bash
# 0. Prerequisites: kind cluster with docker
#    See .agents/skills/k8s-local-provisioner/ for helper scripts

# 1. Install Gateway API CRDs + NGINX Gateway Fabric (once per cluster)
bash .agents/skills/k8s-local-provisioner/scripts/install-gateway-api.sh

# 2. Create the Postgres secret and install PostgreSQL (once per cluster)
#    The password must match the one in overlays/dev/secrets.env
helm repo add bitnami https://charts.bitnami.com/bitnami
kubectl create namespace postgresql
kubectl create secret generic postgresql-secrets \
  --namespace postgresql \
  --from-literal=POSTGRES_PASSWORD='your-strong-password'
helm upgrade --install postgresql bitnami/postgresql \
  --namespace postgresql \
  -f postgres/values.yaml

# 3. Deploy Rails app (creates namespace, Deployment, Service, HPA,
#    ConfigMap, Secret, and HTTPRoute via Gateway API)
kubectl apply -k overlays/dev/

# Teardown
kubectl delete -k overlays/dev/
helm uninstall postgresql --namespace postgresql
helm uninstall ngf --namespace nginx-gateway
kubectl delete namespace rails-app
kubectl delete namespace postgresql
kubectl delete namespace gateway-system
```

## Before deploying

Customize the overlay files for your environment:

| File | What to change |
|---|---|
| `overlays/dev/kustomization.yaml` → `images` | Set `newName` to your registry/image (e.g. `ghcr.io/your-org/rails-app`) |
| `overlays/dev/httproute-patch.yaml` | `hostnames:` — your domain |
| `overlays/dev/secrets.env` | `SECRET_KEY_BASE` — long random string; `POSTGRES_PASSWORD` — must match the secret created in `postgresql` namespace |

Create `overlays/dev/secrets.env` from the template:
```bash
cp overlays/dev/secrets.env.example overlays/dev/secrets.env
# Edit overlays/dev/secrets.env with real values
```

The Service maps `port 80 → targetPort 3000`. The HTTPRoute attaches to the `external-http` Gateway (in `gateway-system` namespace), which uses the `nginx` GatewayClass.

## Architecture

```
gateway/               # Gateway API infrastructure manifests
base/rails-app/        # Shared base Kustomize resources
overlays/dev/          # Dev overlay (namespace: rails-app, 2 replicas)
postgres/values.yaml   # Helm values for bitnami/postgresql
```

- `gateway/` — GatewayClass (reference), Gateway `external-http`, ReferenceGrant (infrastructure-owned)
- `base/rails-app/` — Deployment, HPA (1-10 pods, CPU 70% / mem 80%), ClusterIP Service, HTTPRoute, ConfigMap
- `overlays/dev/` — sets `namespace: rails-app`, patches replicas to 2, generates Secret from `secrets.env`, sets image and HTTPRoute hostname
- `postgres/` — 8Gi PVC, 500m/1Gi requests, metrics enabled, reuses `postgresql-secrets` for password (in `postgresql` namespace)

## Key details

- Routing uses **Gateway API** (HTTPRoute) with NGINX Gateway Fabric as the controller.
- HPA uses `autoscaling/v2` (CPU + memory utilization).
- ConfigMap has `RAILS_ENV=production`, `RAILS_LOG_TO_STDOUT=true`; `DATABASE_URL` is injected via Deployment env (referencing the Helm release `postgresql` service by cluster DNS name).
- Probes: `/healthz` (liveness, 15s delay), `/ready` (readiness, 5s delay) — must be implemented by the Rails app.
- No CI/CD, no tests, no build system in this repo — it is manifests-only.
