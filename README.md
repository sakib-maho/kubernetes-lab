# Kubernetes Lab

[![CI](https://github.com/sakib-maho/kubernetes-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/sakib-maho/kubernetes-lab/actions/workflows/ci.yml)

A portfolio-ready, hands-on Kubernetes learning project built around a deliberately small FastAPI workload. The application exists to make Kubernetes concepts observable without turning application development into the main project.

## Technology stack

- Python 3.13, FastAPI and Uvicorn
- Plain HTML, CSS and JavaScript
- PostgreSQL 17 and Redis 8
- Docker Compose for the local application baseline
- kubectl 1.37, kind 0.33, and Helm 4 for local Kubernetes

## Application architecture

```mermaid
flowchart LR
    Browser[Browser] --> API[FastAPI application]
    API --> DB[(PostgreSQL)]
    API --> Cache[(Redis)]
```

The API serves the frontend and OpenAPI documentation. `/api/database` verifies a PostgreSQL query, while `/api/visits` demonstrates a Redis counter.

## Kubernetes architecture

```mermaid
flowchart TB
    Client[Local client] -->|port-forward| APIService[api ClusterIP Service]
    APIService --> API1[FastAPI Pod 1]
    APIService --> API2[FastAPI Pod 2]
    API1 & API2 -->|postgres:5432| PostgresService[Headless PostgreSQL Service]
    API1 & API2 -->|redis:6379| RedisService[Redis ClusterIP Service]
    PostgresService --> Postgres[PostgreSQL StatefulSet Pod]
    RedisService --> Redis[Redis Deployment Pod]
    Postgres --> PVC[(PersistentVolumeClaim)]
```

```mermaid
flowchart LR
    Local[127.0.0.1 port-forward] --> Traefik[Traefik Ingress, HTTP and HTTPS]
    Traefik --> APIService[api Service]
    OtherPods[Other Pods] -. blocked by NetworkPolicy .-> Data[(PostgreSQL / Redis)]
    APIService --> Data
```

Startup, readiness, and liveness probes are described in [docs/health-management.md](docs/health-management.md). Resource limits, Metrics Server, and the API HPA are described in [docs/resources-autoscaling.md](docs/resources-autoscaling.md). Ingress, TLS, RBAC and NetworkPolicy are described in [docs/ingress-security.md](docs/ingress-security.md). Rolling updates and rollback are described in [docs/release-management.md](docs/release-management.md). Helm packaging is described in [docs/helm-packaging.md](docs/helm-packaging.md), and the complete pipeline is documented in [docs/ci-cd.md](docs/ci-cd.md).

## Prerequisites

- Apple Silicon or x86-64 development machine
- Docker Desktop
- Python 3.11 or newer
- Git
- jq (used by `deploy-app.sh`)

Install the local Kubernetes tools with Homebrew:

```bash
brew install kubernetes-cli kind helm jq
```

The checked-in kind node image runs Kubernetes 1.37.0. Keep `kubectl` within one minor version of the cluster API server.

## Local setup

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -e '.[test]'
pytest
uvicorn app.main:app --reload
```

The liveness endpoint works without PostgreSQL or Redis. Readiness and dependency endpoints require the services configured through `DATABASE_URL` and `REDIS_URL`.

## Docker Compose

```bash
docker compose up --build --wait
curl http://localhost:8000/health/live
curl http://localhost:8000/health/ready
curl http://localhost:8000/api/database
curl http://localhost:8000/api/visits
docker compose down
```

The Compose credentials are intentionally local-only examples. Never reuse them outside this disposable lab.

## Kubernetes deployment

Create and verify the local cluster:

```bash
./scripts/create-cluster.sh
./scripts/verify-cluster.sh
kubectl cluster-info --context kind-kubernetes-lab
```

The cluster has one control-plane node and two workers. Its node image is pinned by tag and digest in the setup script for reproducibility. The script preserves an existing cluster rather than replacing it.

Delete only this lab cluster when you no longer need it:

```bash
./scripts/delete-cluster.sh
```

Application resources will live under `k8s/` in the workloads phase. See [the cluster architecture guide](docs/cluster-architecture.md) for concepts and commands.

### Core workload exercises

Apply the persistent Phase 3 resources:

```bash
kubectl --context kind-kubernetes-lab apply -f k8s/core/00-namespace.yaml
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab apply -k k8s/core
./scripts/verify-core-workloads.sh
```

The namespace is managed separately because later phases share it. The Kustomize base creates the ConfigMap, two-replica NGINX Deployment, and ClusterIP Service. The standalone Pod is intentionally separate because it is a temporary lifecycle exercise:

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab apply -f k8s/core/02-standalone-pod.yaml
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab logs standalone-pod
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab delete -f k8s/core/02-standalone-pod.yaml
```

`./scripts/cleanup-core-workloads.sh` removes only the named Phase 3 resources. It deliberately preserves the shared namespace and any future application resources.

See [the core workloads guide](docs/core-workloads.md) for scaling, self-healing, Service discovery, and troubleshooting exercises.

### Application deployment

Build and load the versioned image, generate an ignored local Secret input, deploy, and verify:

```bash
./scripts/build-app-image.sh
./scripts/generate-app-secret.sh
./scripts/deploy-app.sh
./scripts/verify-app.sh
```

The deployment contains two FastAPI replicas, one Redis replica, and one PostgreSQL StatefulSet replica. PostgreSQL uses a 1 Gi PersistentVolumeClaim. Services provide stable DNS names even when Pod IPs change.

Access the frontend locally:

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab \
  port-forward service/api 18000:8000
```

Open `http://127.0.0.1:18000`. Run `./scripts/verify-postgres-persistence.sh` to replace the PostgreSQL Pod and confirm its test row survives. See [the application deployment guide](docs/application-deployment.md) for architecture, storage behavior, and cleanup.

## Helm

The chart in `helm/kubernetes-lab` packages the application (FastAPI, PostgreSQL, Redis, HPA, probes, resources, optional Ingress, NetworkPolicies). Credentials are referenced by Secret name only. Traefik and Metrics Server stay separate, and the Kustomize-managed `kubernetes-lab` namespace is not adopted. Details: [docs/helm-packaging.md](docs/helm-packaging.md); verify with `./scripts/verify-helm.sh` and remove test resources with `./scripts/cleanup-helm.sh`.

```mermaid
flowchart LR
    Kustomize[Kustomize scripts] --> Lab[namespace kubernetes-lab - original app]
    Helm[helm install lab] --> Test[namespace helm-test - disposable release]
    Secret[(existing Secret lab-db)] -. referenced by name .-> Test
    Test --> PVC[(StatefulSet PVC - kept on uninstall)]
```

## Health checks and autoscaling

- `/health/live` reports whether the application process can serve requests.
- `/health/ready` checks PostgreSQL and Redis before accepting traffic.
- Resource requests/limits, Metrics Server, and an HPA (2–5 API replicas, 50% CPU) are in place; run `./scripts/install-metrics-server.sh`, `./scripts/load-test-hpa.sh`, and `./scripts/verify-resources.sh`.

## CI/CD

GitHub Actions ([`ci.yml`](.github/workflows/ci.yml), details in [docs/ci-cd.md](docs/ci-cd.md)) runs on pull requests, pushes to `main` and manual dispatch with a read-only token, SHA-pinned actions and bounded timeouts. Failure exercises (outages, load, OOM) run only on `main` pushes or manual dispatch.

```mermaid
flowchart LR
    Trigger[PR / push main / dispatch] --> Static[Static: pytest, shellcheck, helm lint + schema]
    Static --> Int[Integration: ephemeral kind cluster]
    Int --> Steps[Kustomize deploy, Metrics Server, Ingress, NetworkPolicy, release + rollback, isolated Helm + helm test]
    Static --> Exer[Failure exercises: main / manual only]
    Int -. on failure .-> Diag[Sanitized diagnostics artifact]
```

## Rolling updates and rollback

Rolling updates with `maxUnavailable: 0` kept ready endpoints at 2 or more and showed no failed requests in a 5 req/s sample (this sampler cannot prove zero downtime). Failed-rollout handling and `kubectl rollout undo` are implemented; run `./scripts/build-app-image.sh 0.3.0` then `./scripts/verify-release.sh`. See [docs/release-management.md](docs/release-management.md).

## Troubleshooting exercises

`./scripts/troubleshoot.sh` reproduces, diagnoses, fixes and verifies nine failures in a disposable namespace (CrashLoopBackOff, Pending from insufficient resources, Service selector/targetPort, DNS, missing ConfigMap/Secret, PVC binding, cordon/drain/uncordon, PodDisruptionBudget, stateless recovery after a worker stops). PostgreSQL's node is never disturbed. See the [runbook and symptom-to-command table](docs/troubleshooting.md). The exercises run in CI only on `main` pushes and manual dispatch.

## Troubleshooting

- `Cannot connect to the Docker daemon`: start Docker Desktop and wait for `docker info` to succeed.
- Run `./scripts/verify-health.sh` to simulate dependency outages and probe failures with automatic restoration.
- Readiness returns `503`: inspect PostgreSQL and Redis health and confirm their connection URLs.
- Port `8000` is busy: stop the conflicting process or change the Compose port mapping.

## Security considerations

- The application image runs as a non-root user.
- Secrets are supplied through environment variables and `.env` is ignored.
- Kubernetes Secret values are generated locally in ignored `k8s/app/secret.env`; only key references are committed.
- The repository contains no production credentials.
- Local Compose credentials are explicitly disposable and must not be reused.
- The application image runs as non-root; infrastructure components drop capabilities where configured. The lab also uses least-privilege RBAC, data-tier NetworkPolicies, and a read-only GitHub Actions token.
- This lab has no application authentication, external secret manager, image signing, admission policy or production vulnerability gate.

## Verified test results

Final local review on 2026-12-09 (Asia/Tokyo):

- `pytest -q`: 5 passed (one upstream FastAPI/Starlette test-client deprecation warning on Python 3.15).
- Every shell script passed `bash -n`; CI runs ShellCheck at error severity.
- `helm lint --strict` and `helm template` passed; all application, ingress and security Kustomize trees passed server-side dry-run.
- The preserved cluster had three Ready Kubernetes 1.37.0 nodes, four Ready application Pods, ready EndpointSlices and the original 1 Gi PostgreSQL PVC bound.
- `docker compose config --quiet`: passed.
- `docker compose up --build --wait`: FastAPI, PostgreSQL, and Redis became healthy on Apple Silicon.
- Runtime checks returned `alive`, `ready`, database `lab`, and an incrementing Redis visit count.
- kubectl 1.37.3, kind 0.33.0, Helm 4.3.3, and Kubernetes 1.37.0 were verified on ARM64.
- All three kind nodes reached `Ready`; API readiness, system pods, cluster DNS, and pod-to-Service connectivity passed.
- The core workload Deployment scaled from two replicas to three and back, recovered a deleted managed Pod, and kept its two baseline replicas across both worker nodes.
- The ClusterIP Service resolved through cluster DNS and exposed two ready EndpointSlice addresses.
- FastAPI, Redis, and PostgreSQL deployed successfully; all Services had ready EndpointSlices and the PostgreSQL claim was Bound.
- The frontend and every API endpoint passed through port-forwarding; PostgreSQL data survived Pod replacement and the Redis counter advanced across both API replicas.

The CI badge links to fresh-checkout runs on disposable GitHub-hosted kind clusters. See [the learning log](docs/learning-log.md) for commands and observed behavior, [interview notes](docs/interview-notes.md) for concise explanations, and [production considerations](docs/production-considerations.md) for recommendations that are not implemented here.

## Limitations and production considerations

This is a local learning environment, not a production reference architecture. kind's local-path storage is tied to a cluster node and has no backup, replication, or multi-node failover. The lab uses self-signed TLS, a single PostgreSQL replica, disposable Redis and one tested Kubernetes version. PostgreSQL HA, backups, external secret management, image signing, production observability and multi-zone recovery require additional design; see [production considerations](docs/production-considerations.md).

## Roadmap

See [the implementation roadmap](docs/roadmap.md).
