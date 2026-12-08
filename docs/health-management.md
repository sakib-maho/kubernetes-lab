# Kubernetes health management

## Probe model

```mermaid
flowchart TB
    Kubelet[kubelet] -->|startupProbe /health/live| API[FastAPI container]
    Kubelet -->|readinessProbe /health/ready| API
    Kubelet -->|livenessProbe /health/live| API
    API -->|readiness only| PG[(PostgreSQL)]
    API -->|readiness only| Redis[(Redis)]
    Kubelet -->|exec pg_isready| PG
    Kubelet -->|exec redis-cli ping| Redis
    API -.Ready condition.-> Slice[EndpointSlice api endpoint ready=true/false]
    Slice --> Service[Service api]
    Kubelet -.failed liveness or startup.-> Restart[container restart]
```

| Probe | Question | On failure |
| --- | --- | --- |
| Startup | Has the process finished starting? Disables liveness/readiness until it passes. | Container restarted after `failureThreshold` failures |
| Readiness | Should this Pod receive traffic? | Endpoint `ready` condition becomes false, so Services stop routing to it; no restart |
| Liveness | Is the process stuck? | Container restarted |

## Configuration

| Workload | Startup | Readiness | Liveness |
| --- | --- | --- | --- |
| api | `/health/live`, every 2 s, 30 failures (60 s) | `/health/ready`, every 5 s, 2 failures | `/health/live`, every 10 s, 3 failures |
| postgres | `pg_isready`, every 2 s, 60 failures | `pg_isready`, every 5 s, 2 failures | `pg_isready`, every 10 s, 6 failures |
| redis | `redis-cli ping`, every 2 s, 30 failures | `redis-cli ping`, every 5 s, 2 failures | `redis-cli ping`, every 10 s, 3 failures |

Design rule: API liveness never touches PostgreSQL or Redis. A dependency outage therefore makes the API unready (traffic stops) but does not restart containers, which could not fix an external failure and would only add load.

## Verification

```bash
./scripts/verify-health.sh
```

The script bounds every wait, scales PostgreSQL and Redis to zero separately, patches the API probes to fail on purpose, and restores everything from the manifests in an `EXIT` trap. PostgreSQL's PVC is never touched; scaling the StatefulSet to zero keeps it.

Useful inspection commands:

```bash
kubectl -n kubernetes-lab get pod <pod> -o jsonpath='{.status.conditions}'
kubectl -n kubernetes-lab get pods -o wide
kubectl -n kubernetes-lab get endpointslices -l kubernetes.io/service-name=api -o yaml
kubectl -n kubernetes-lab describe pod <pod>
kubectl -n kubernetes-lab get events --sort-by=.lastTimestamp
kubectl -n kubernetes-lab logs <pod> --previous
```
