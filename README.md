# ror-k8s — Ruby on Rails on Kubernetes

Kubernetes manifests for a scalable Ruby on Rails application fronted by
nginx ingress and backed by PostgreSQL (bitnami chart).

## Prerequisites

- Kubernetes cluster (v1.25+)
- `kubectl` configured to your cluster
- `helm` v3+ installed
- `ingress-nginx` controller installed in the cluster

## Setup

### 1. Install ingress-nginx controller

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace
```

### 2. Install PostgreSQL

```bash
helm repo add bitnami https://charts.bitnami.com/bitnami
helm upgrade --install postgresql bitnami/postgresql \
  --namespace rails-app --create-namespace \
  -f postgres/values.yaml
```

### 3. Build and push the Rails app image

```bash
docker build -t ghcr.io/CHANGE_ME_ORG/rails-app:latest .
docker push ghcr.io/CHANGE_ME_ORG/rails-app:latest
```

### 4. Deploy the Rails app

```bash
kubectl apply -k overlays/dev/
```

### 5. Verify

```bash
kubectl get all -n rails-app
kubectl get ingress -n rails-app
```

## Configuration

### Required changes before deploying

| File | Value to change |
|---|---|
| `base/rails-app/deployment.yaml` | `image:` — set your org/image |
| `base/rails-app/ingress.yaml` | `host:` — set your domain |
| `base/rails-app/secrets.yaml` | `SECRET_KEY_BASE` — replace with `echo -n "..." \| base64` |
| `base/rails-app/secrets.yaml` | `POSTGRES_PASSWORD` — match the password in `postgres/values.yaml` |
| `postgres/values.yaml` | `auth.password` — set a strong password |
| `overlays/dev/deployment-patch.yaml` | Adjust `replicas` if needed |

### Structure

```
ror-k8s/
├── README.md
├── base/
│   └── rails-app/          # Base manifests (common to all environments)
│       ├── kustomization.yaml
│       ├── deployment.yaml  # Rails Deployment
│       ├── hpa.yaml         # HorizontalPodAutoscaler (CPU/memory)
│       ├── service.yaml     # ClusterIP Service
│       ├── ingress.yaml     # nginx Ingress
│       ├── configmap.yaml   # RAILS_ENV, DATABASE_URL, etc.
│       └── secrets.yaml     # SECRET_KEY_BASE, DB password
├── overlays/
│   └── dev/                 # Dev overlay
│       ├── kustomization.yaml
│       └── deployment-patch.yaml
└── postgres/
    └── values.yaml          # Helm values for bitnami/postgresql
```

## Scaling

The HPA is configured to scale between 1 and 10 pods based on CPU (70%)
and memory (80%) utilization. Adjust in `base/rails-app/hpa.yaml`.

## Teardown

```bash
kubectl delete -k overlays/dev/
helm uninstall postgresql --namespace rails-app
helm uninstall ingress-nginx --namespace ingress-nginx
kubectl delete namespace rails-app
```
