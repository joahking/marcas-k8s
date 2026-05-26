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

## Provided scripts

| Script | Purpose |
|---|---|
| `scripts/install-ingress-nginx.sh` | Installs the ingress-nginx controller via Helm into the `ingress-nginx` namespace. Idempotent — safe to re-run. |
| `scripts/test-ingress-nginx.sh` | Deploys a test nginx pod + service + ingress and curls through the controller to verify end-to-end routing. Self-cleaning — removes test resources on exit. |
| `scripts/install-postgresql.sh` | Installs bitnami/postgresql via Helm into the `postgresql` namespace. Creates namespace + secret, accepts password via arg/env var or auto-generates one. Idempotent — safe to re-run. |
| `scripts/test-postgresql.sh` | Validates PostgreSQL health: checks namespace, secret, pod status, and runs `SELECT 1` via psql. No resources created or modified. |