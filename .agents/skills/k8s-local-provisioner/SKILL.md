---
name: k8s-local-provisioner
description: Use this skill to provision local kubernetes clusters
---

## K8s Local Provisioner

This skill allows an agent to provision a local kubernetes cluster.

## Requirements

In order to be able to provision a local kubernetes cluster, we need a few tools:

* curl
* helm
* kind
* kubectl
* docker cli

If any of these tools are not installed, use the provided scripts from the skill to install these.

## Gateway API resources

The `gateway/` directory at the repo root contains Gateway API manifests for an NGINX Gateway Fabric based ingress alternative:

| File | Kind | Scope | Purpose |
|---|---|---|---|
| `gateway/gatewayclass.yaml` | `GatewayClass` | Cluster | Defines the `nginx-gateway` gateway class (controller: `gateway.nginx.org/nginx-gateway-controller`). Includes commented alternatives for Istio, Contour, Traefik. |
| `gateway/gateway.yaml` | `Gateway` | `gateway-system` | The `external-http` gateway — listeners on port 80 (HTTP) and 443 (HTTPS with TLS). Routes only accepted from `rails-app` namespace by default. |
| `gateway/referencegrant.yaml` | `ReferenceGrant` | `rails-app` | Allows the Gateway in `gateway-system` to reference a TLS Secret in `rails-app`. |

These are the **infrastructure-owned** resources (Phase 1). The **app-owned** `HTTPRoute` lives in `base/rails-app/` (see AGENTS.md).

Migration phases:
1. **Phase 1** — Run `install-gateway-api.sh` to deploy NGINX Gateway Fabric, GatewayClass, and Gateway. Coexists with ingress-nginx.
2. **Phase 2** — Run `install-gateway-routes.sh` to deploy the app overlay (adds `HTTPRoute` alongside existing Ingress). Run `test-gateway-routes.sh` to verify both routes.
3. **Phase 3** — Cut over: update DNS, remove Ingress, optionally uninstall ingress-nginx.

## Provided scripts

| Script | Purpose |
|---|---|---|
| `scripts/install-ingress-nginx.sh` | Installs the ingress-nginx controller via Helm into the `ingress-nginx` namespace. Idempotent — safe to re-run. |
| `scripts/test-ingress-nginx.sh` | Deploys a test nginx pod + service + ingress and curls through the controller to verify end-to-end routing. Self-cleaning — removes test resources on exit. |
| `scripts/install-postgresql.sh` | Installs bitnami/postgresql via Helm into the `postgresql` namespace. Creates namespace + secret, accepts password via arg/env var or auto-generates one. Idempotent — safe to re-run. |
| `scripts/test-postgresql.sh` | Validates PostgreSQL health: checks namespace, secret, pod status, and runs `SELECT 1` via psql. No resources created or modified. |
| `scripts/install-gateway-api.sh` | Installs NGINX Gateway Fabric controller + Gateway API CRDs + applies `gateway/` manifests (GatewayClass, Gateway, ReferenceGrant). Idempotent — safe to re-run. |
| `scripts/test-gateway-api.sh` | Deploys a test nginx pod + service + HTTPRoute and curls through the NGINX Gateway Fabric to verify end-to-end Gateway API routing. Self-cleaning — removes test resources on exit. |
| `scripts/install-gateway-routes.sh` | Phase 2: deploys the Rails app overlay via kustomize (creates Ingress + HTTPRoute side by side). Requires `overlays/dev/secrets.env`. Waits for HTTPRoute to be Accepted by the Gateway. |
| `scripts/test-gateway-routes.sh` | Phase 2 end-to-end test: deploys a temporary nginx backend (if no Rails app is running), then verifies routing through both the Gateway API (HTTPRoute) and the Ingress (ingress-nginx). Self-cleaning. |