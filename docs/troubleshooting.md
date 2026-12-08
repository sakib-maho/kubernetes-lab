# Troubleshooting runbook

Exercises: `./scripts/troubleshoot.sh [--allow-node-stop] [exercise...]` in the disposable namespace `troubleshoot-lab`; remove with `./scripts/cleanup-troubleshoot.sh`. Exercise names: `crashloop pending selector dns missing-refs pvc drain pdb node-failure` (`node-failure` stops a worker container and needs `--allow-node-stop`).

Safety plan: the script finds the node running `postgres-0` and never cordons, drains or stops it (its PVC is node-bound). Disruption targets another worker; `kubectl drain` uses `--pod-selector` so only disposable pods are evicted; a trap uncordons / restarts the node. The original namespace is read-only and compared before/after (PVC UID, `app-secrets`, API Deployment generation, `postgres-0` UID).

## General method

1. `kubectl get pods -o wide`, then `kubectl describe pod <p>` (Events at the bottom).
2. `kubectl get events --sort-by=.lastTimestamp` for the namespace.
3. `kubectl logs <p> [--previous]` for runtime failures.
4. Identify the layer: scheduling -> image/config -> container runtime -> readiness -> Service/DNS -> network policy.
5. Change one thing, then re-check the same symptom.

## Symptom to command

| Symptom | Look with | Typical root cause | Fix |
|---|---|---|---|
| `Error` / `CrashLoopBackOff`, restarts climbing | `logs --previous`, `get pod -o jsonpath='{..lastState.terminated.exitCode}'`, event `Back-off restarting failed container` | process exits (bad command/env) | fix command/config, roll out |
| Pod `Pending`, `PodScheduled=False` | `describe pod` -> `FailedScheduling` message; `describe node` Allocatable | requests exceed capacity, taints, selectors | lower requests / add capacity / tolerate |
| `CreateContainerConfigError` | events: `configmap "x" not found` / `secret "x" not found` | referenced ConfigMap/Secret/key missing | create it (or fix the name/key), recreate pod |
| PVC `Pending`, Pod `Pending` with "unbound immediate PersistentVolumeClaims" | `describe pvc`, `get storageclass` | StorageClass missing/typo (immutable on PVC) | recreate disposable PVC with a valid class |
| Service has no endpoints | `get endpointslices -l kubernetes.io/service-name=<svc>`, `get pods --show-labels` | selector does not match pod labels | fix selector |
| Endpoints exist but connection refused | `get svc -o yaml` targetPort vs container port | wrong `targetPort` | fix targetPort |
| Name does not resolve | `exec <pod> -- cat /etc/resolv.conf`, `get svc <name>`, `kubectl -n kube-system get deploy coredns`, CoreDNS logs | misspelled Service, wrong namespace, broken `dnsPolicy`/`dnsConfig` | correct name (`svc.ns.svc.cluster.local`), remove override |
| Node `SchedulingDisabled` | `get nodes` | cordoned/drained | `kubectl uncordon <node>` |
| `drain` hangs / "Cannot evict pod ... disruption budget" | `get pdb`, `disruptionsAllowed` | PDB allows 0 disruptions | loosen PDB (`maxUnavailable: 1`) or add replicas |
| Node `NotReady`, pods `Terminating`/`Unknown` | `describe node` conditions, `get pods -o wide` | node down | replicas are recreated after the toleration window (default 300s; the exercise uses 15s); restart node |

## Observed behaviour worth knowing

- In this cluster (Kubernetes 1.37) a crashing pod often shows `STATUS Error` between restarts; the waiting reason `CrashLoopBackOff` is only visible during backoff, so the exercise checks the kubelet's `Back-off restarting failed container` event instead of the waiting reason.
- `kubectl delete pod` is a legitimate fix step after creating a missing ConfigMap/Secret, to skip kubelet retry backoff.
- A PVC's `storageClassName` cannot be changed; the exercise recreates the disposable PVC. Never do this to `postgres-data-postgres-0`.
- Node-level exercises affect any pods on that node: `node-failure` briefly takes down whatever original workloads (API replica, Redis, Traefik) run there; they recover on restart. It never targets the PostgreSQL node.
