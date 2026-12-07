# Kubernetes learning log

This log records concepts, commands, observed output, failures, and solutions. Results are never added before they are observed.

## Phase 1 — Project foundation

### Concepts

- A small, deterministic workload makes orchestration behavior easier to observe.
- Liveness answers “should this process be restarted?” while readiness answers “should this instance receive traffic?”
- Dependency failures should make readiness fail without making the liveness endpoint depend on external systems.

### Exercises

- Run the test suite and identify which external dependencies are replaced with fakes.
- Start the Compose stack and compare `/health/live` with `/health/ready` while stopping Redis.

### Verification

Verified on 2026-12-07 (Asia/Tokyo):

```text
$ .venv/bin/pytest -q
4 passed, 1 warning in 0.60s

$ docker compose up --build --wait
FastAPI: healthy
PostgreSQL: healthy
Redis: healthy

$ docker compose exec -T app python <HTTP smoke-check>
/health/live {"status":"alive"}
/health/ready {"status":"ready","database":"connected","cache":"connected"}
/api/database {"database":"lab"}
/api/visits {"visits":1}
```

The warning is an upstream deprecation notice from FastAPI's current `TestClient` path on Python 3.15; it does not fail the suite. The container uses Python 3.13.

## Phase 2 — Local tooling and kind cluster

### Concepts

- kind runs each Kubernetes node as a Docker container. The node still runs normal Kubernetes components through `kubeadm` and containerd.
- The control plane hosts the API server, scheduler, controller manager, and etcd. Worker nodes provide additional capacity for application Pods.
- Namespaces partition names and access within one cluster; they do not create separate clusters.
- The kubectl client must remain within one minor version of the API server. kubectl 1.32.2 was therefore replaced with 1.37.3 before creating the Kubernetes 1.37.0 cluster.

### Commands and exercises

```bash
kubectl config current-context
kubectl get nodes -o wide
kubectl get pods --all-namespaces -o wide
kubectl get namespaces
kubectl get --raw='/readyz?verbose'
./scripts/verify-cluster.sh
```

Try `kubectl get pods` both with and without `--namespace kube-system`. The default namespace changes which resources kubectl lists.

### Verified results

Verified on 2026-12-07 (Asia/Tokyo):

```text
Docker client/server: 28.3.3, ARM64
kubectl client: v1.37.3
kind: v0.33.0
Helm: v4.3.3
Kubernetes API server and nodes: v1.37.0

kubernetes-lab-control-plane   Ready   control-plane
kubernetes-lab-worker          Ready   <none>
kubernetes-lab-worker2         Ready   <none>

API server: readyz check passed
System pods: 12/12 Running and Ready
DNS: kubernetes.default.svc.cluster.local -> 10.96.0.1
Connectivity: temporary Pod reached kubernetes.default.svc:443
```

The verification Pod was deleted after the checks. Re-running `create-cluster.sh` detected the existing cluster and left it unchanged.
