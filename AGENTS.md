# ror-k8s — Agent Guide

Kustomize manifests for a Ruby on Rails app + bitnami/postgresql on Kubernetes.

## Deploy

```bash
# 1. Install ingress-nginx (once)
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace

# 2. Install PostgreSQL (once per cluster)
helm repo add bitnami https://charts.bitnami.com/bitnami
helm upgrade --install postgresql bitnami/postgresql \
  --namespace rails-app --create-namespace \
  -f postgres/values.yaml

# 3. Deploy Rails app
kubectl apply -k overlays/dev/

# Teardown
kubectl delete -k overlays/dev/
helm uninstall postgresql --namespace rails-app
helm uninstall ingress-nginx --namespace ingress-nginx
kubectl delete namespace rails-app
```

## Before deploying

Replace every `CHANGE_ME` / `CHANGE_ME_ORG` / placeholder:

| File | What to change |
|---|---|
| `base/rails-app/deployment.yaml:17` | `image:` — your registry/image |
| `base/rails-app/ingress.yaml:11` | `host:` — your domain |
| `base/rails-app/secrets.yaml:8` | `SECRET_KEY_BASE` — `echo -n "..." \| base64` |
| `base/rails-app/secrets.yaml:10` | `POSTGRES_PASSWORD` — match `postgres/values.yaml` |
| `postgres/values.yaml:11` | `auth.password` — strong password |

The Service maps `port 80 → targetPort 3000`. The Ingress expects `ingress-nginx` (ingressClassName: nginx).

## Architecture

```
base/rails-app/        # Shared base Kustomize resources
overlays/dev/          # Dev overlay (namespace: rails-app, 2 replicas)
postgres/values.yaml   # Helm values for bitnami/postgresql
```

- `base/rails-app/` — Deployment, HPA (1-10 pods, CPU 70% / mem 80%), ClusterIP Service, Ingress, ConfigMap, Secret
- `overlays/dev/` — sets `namespace: rails-app`, patches replicas to 2
- `postgres/` — 8Gi PVC, 500m/1Gi requests, metrics enabled, reuses `rails-app-secrets` for password

## Key details

- HPA uses `autoscaling/v2` (CPU + memory utilization).
- ConfigMap has `RAILS_ENV=production`, `RAILS_LOG_TO_STDOUT=true`, `DATABASE_URL` referencing the Helm release `postgresql` service by cluster DNS name.
- Probes: `/healthz` (liveness, 15s delay), `/ready` (readiness, 5s delay) — must be implemented by the Rails app.
- No CI/CD, no tests, no build system in this repo — it is manifests-only.
