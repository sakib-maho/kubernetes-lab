# Interview notes

Concise explanations below are backed by exercises in this repository.

## Core concepts

- **Pod vs Deployment:** a Pod is one scheduling unit. A Deployment owns ReplicaSets, converges replica count and performs rolling updates. Deleting a managed Pod caused the Deployment to create a replacement; deleting a standalone Pod did not.
- **Deployment vs StatefulSet:** Deployments suit interchangeable replicas. StatefulSets give stable identity and per-replica storage. PostgreSQL uses `postgres-0` and a retained PVC; Redis and FastAPI use Deployments.
- **Service and DNS:** a Service provides a stable virtual address and DNS name while EndpointSlices track selected Pod addresses and readiness conditions. Unready endpoints are excluded from normal Service traffic but can remain listed with `ready=false`. FastAPI connects to `postgres:5432` and `redis:6379`, not Pod IPs.
- **PV vs PVC:** a PVC is a workload's storage request; a PV is the bound storage resource. kind's local-path provisioner is node-local and is not highly available.
- **ConfigMap vs Secret:** ConfigMaps hold non-sensitive configuration. Secrets separate sensitive values from manifests but are not automatically encrypted or externally managed. This lab generates ignored local Secret input and commits only references.
- **Probes:** startup delays liveness/readiness until startup succeeds; readiness controls traffic eligibility; liveness restarts a failed container. Dependency outages made FastAPI endpoints unready (excluded from Service traffic, still listed with `ready=false`) without restarting it, while a genuine liveness failure increased the container restart count.
- **Requests, limits and HPA:** requests influence scheduling and HPA utilization; limits constrain use. The HPA scales FastAPI from 2 to 5 based on CPU metrics and returns to its minimum after load.
- **Rolling update and rollback:** `maxUnavailable: 0` and `maxSurge: 1` retain ready old replicas while new ones qualify. A bad image stalled safely; `kubectl rollout undo` restored the prior Pod template. Database changes require a separate rollback strategy.
- **Helm vs Kustomize:** Kustomize composes plain manifests. Helm templates a configurable release and records revisions. Both paths are tested; Helm references an existing Secret and owns an isolated test namespace.

## Real troubleshooting examples

- **Service had no traffic:** a selector mismatch produced no matching EndpointSlice addresses. Comparing Service selectors with Pod labels identified the cause; correcting the selector restored DNS-backed connectivity.
- **Pending Pod:** an impossible resource request left the Pod unscheduled. `kubectl describe pod` and events showed `Insufficient` resources; reducing the request allowed scheduling.
- **Crash loop:** Kubernetes 1.37 sometimes displayed `Error` between restarts. The kubelet `Back-off restarting failed container` event, exit code and Pod command were stronger evidence than relying on one STATUS string.
- **Readiness outage without restart:** stopping PostgreSQL or Redis made `/health/ready` return 503 and made the FastAPI endpoints unready (excluded from Service traffic, still listed with `ready=false`). `/health/live` stayed healthy, so Kubernetes did not restart containers; readiness recovered automatically after the dependency returned.
- **PDB during drain:** `minAvailable: 3` for three replicas blocked eviction. Changing the exercise to `maxUnavailable: 1` allowed a controlled drain while the sampler confirmed the allowed availability floor.
- **Failed rollout:** an unavailable image reached `ErrImagePull`/`ImagePullBackOff`; the old ReplicaSet remained available. Events, rollout conditions and ReplicaSet state established the cause before rollback.
- **CI-only races:** immediate rollback and HPA checks occasionally observed stale rollout conditions or missing fresh metrics. Bounded polling for the desired state replaced single evaluations.
- **Safe troubleshooting cleanup:** cleanup validates namespace ownership, restores only nodes recorded as modified, reports restoration failures, preserves the original exit status and collects CI diagnostics before cleanup.

## Honest boundaries

Observed request samples found no failures in specific runs, but they do not prove zero downtime. The project validates Kubernetes 1.37 on kind, not multi-zone availability, production security, capacity or disaster recovery.
