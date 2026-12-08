# Kubernetes Lab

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
flowchart LR
    Client --> Ingress[Ingress]
    Ingress --> Service[Application Service]
    Service --> Pods[FastAPI Pods]
    Pods --> Postgres[(PostgreSQL)]
    Pods --> Redis[(Redis)]
```

This is the target architecture. Kubernetes manifests and Helm packaging are added incrementally so the Git history records each learning phase.

## Prerequisites

- Apple Silicon or x86-64 development machine
- Docker Desktop
- Python 3.11 or newer
- Git

Install the local Kubernetes tools with Homebrew:

```bash
brew install kubernetes-cli kind helm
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

## Helm

Planned for the packaging phase. The chart will live under `helm/`.

## Health checks and autoscaling

- `/health/live` reports whether the application process can serve requests.
- `/health/ready` checks PostgreSQL and Redis before accepting traffic.
- Resource requests, limits, Metrics Server, and HPA are introduced in the autoscaling phase.

## CI/CD

Planned: GitHub Actions will test the app, build its image, create an ephemeral kind cluster, deploy the workload, and run smoke tests.

## Rolling updates and rollback

Planned for the deployment operations phase and documented with verified commands when implemented.

## Troubleshooting

- `Cannot connect to the Docker daemon`: start Docker Desktop and wait for `docker info` to succeed.
- Readiness returns `503`: inspect PostgreSQL and Redis health and confirm their connection URLs.
- Port `8000` is busy: stop the conflicting process or change the Compose port mapping.

## Security considerations

- The application image runs as a non-root user.
- Secrets are supplied through environment variables and `.env` is ignored.
- The repository contains no production credentials.
- Local Compose credentials are explicitly disposable and must not be reused.

## Verified test results

Verified locally on 2026-12-07:

- `pytest -q`: 4 passed (one upstream FastAPI/Starlette test-client deprecation warning on Python 3.15).
- `docker compose config --quiet`: passed.
- `docker compose up --build --wait`: FastAPI, PostgreSQL, and Redis became healthy on Apple Silicon.
- Runtime checks returned `alive`, `ready`, database `lab`, and an incrementing Redis visit count.
- kubectl 1.37.3, kind 0.33.0, Helm 4.3.3, and Kubernetes 1.37.0 were verified on ARM64.
- All three kind nodes reached `Ready`; API readiness, system pods, cluster DNS, and pod-to-Service connectivity passed.
- The core workload Deployment scaled from two replicas to three and back, recovered a deleted managed Pod, and kept its two baseline replicas across both worker nodes.
- The ClusterIP Service resolved through cluster DNS and exposed two ready EndpointSlice addresses.

See [the learning log](docs/learning-log.md) for commands and observed behavior.

## Limitations and production considerations

This is a local learning environment, not a production reference architecture. PostgreSQL and Redis persistence, backups, TLS, high availability, network policies, external secret management, managed data services, image signing, and production observability require additional design.

## Roadmap

See [the implementation roadmap](docs/roadmap.md).
