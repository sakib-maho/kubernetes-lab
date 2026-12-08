# Release management: rolling updates and rollback

```mermaid
flowchart LR
    Client[curl via Ingress] --> Traefik --> Svc[Service api]
    Svc --> RS1[ReplicaSet 0.2.0]
    Svc --> RS2[ReplicaSet 0.3.0]
    Deploy[Deployment api<br/>maxUnavailable 0, maxSurge 1] --> RS1
    Deploy --> RS2
    HPA[HPA] -->|owns replicas| Deploy
    RS2 -. bad image / bad readiness probe: never Ready .-> Stuck[rollout stalls, old Pods keep serving]
    Stuck -->|kubectl rollout undo| RS1
```

## Strategy

`k8s/app/07-api-deployment.yaml` sets `RollingUpdate` with `maxUnavailable: 0` and `maxSurge: 1`, so a new Pod must be Ready (and stay so for `minReadySeconds: 5`) before an old Pod is removed; `progressDeadlineSeconds: 90` marks a stalled rollout as failed; `revisionHistoryLimit: 5` keeps rollback targets. The manifest still omits `replicas`: the HPA owns it.

The application reports its version at `/api/version`. The version is baked into the image (`APP_VERSION` build argument) by `./scripts/build-app-image.sh <version>`; images `0.2.0` (manifest baseline) and `0.3.0` were built for the exercises.

## Scripts

| Script | Purpose |
| --- | --- |
| `scripts/release.sh <version> [--rollback-on-failure]` | `set image`, change-cause annotation, bounded `rollout status`, diagnostics on failure |
| `scripts/rollback.sh [revision]` | `kubectl rollout undo` (optionally `--to-revision`) and history |
| `scripts/verify-release.sh` | Full exercise under continuous Ingress traffic; restores the manifest version on exit |

Inspection: `kubectl rollout status|history deployment/api`, `kubectl get rs -o wide`, `kubectl describe deployment api`, `kubectl get events --sort-by=.lastTimestamp`.

## Failed rollouts

An unavailable image tag (`ErrImagePull`/`ImagePullBackOff`) and a readiness probe pointing at a missing path both leave the new ReplicaSet at 1 Pod that never becomes Ready. Because `maxUnavailable` is 0 the old Pods are never removed, the Service keeps its two ready endpoints, and after the deadline the Deployment reports `Progressing=False (ProgressDeadlineExceeded)` while `Available=True`. Kubernetes does not roll back automatically; `kubectl rollout undo` does.

## Why rollback does not undo database migrations

A rollback changes only the Pod template (and thus the image and its configuration). PostgreSQL lives outside the ReplicaSet, in a StatefulSet and PVC, and a schema migration is a change to that persistent state. Reverting the application leaves the migrated schema and any data written in the new format in place. Old code may then fail against the new schema. Safe releases use backward-compatible, expand-then-contract migrations (add columns first, switch code, remove old columns in a later release) and keep rollbacks within what the old code can still read. This lab has no schema migrations; the exercises verify that data written before the release survives it.

## HPA ownership

Rolling updates and rollbacks change the Pod template, not `spec.replicas`. The exercises assert that the replica count before and after equals the HPA's desired replicas. Pre-existing coverage: `load-test-hpa.sh` redeploys with `kubectl apply` while scaled to 5 replicas and the count stays 5. Release exercises themselves ran at the 2-replica minimum.
