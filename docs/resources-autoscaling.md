# Resource management and autoscaling

```mermaid
flowchart TB
    Kubelet[kubelet cAdvisor] --> MS[Metrics Server v0.9.1]
    MS -->|metrics.k8s.io| HPA[HPA autoscaling/v2<br/>CPU 50% of request, 2-5]
    HPA -->|scale subresource| Deploy[Deployment api]
    Deploy --> Pods[FastAPI Pods]
    Load[Temporary load-generator Pod] -->|HTTP api:8000| Svc[Service api]
    Svc --> Pods
    Scheduler[kube-scheduler] -->|requests + topology spread<br/>matchLabelKeys pod-template-hash| Pods
```

## Requests and limits

| Workload | CPU request / limit | Memory request / limit |
| --- | --- | --- |
| api | 100m / 500m | 128Mi / 256Mi |
| postgres | 100m / 500m | 256Mi / 512Mi |
| redis | 50m / 200m | 64Mi / 128Mi |

Requests drive scheduling and HPA utilization (percentage of request). CPU limits throttle; exceeding a memory limit is fatal (`OOMKilled`, exit 137). Values are sized from observed idle usage (api about 60Mi, postgres about 19Mi, redis about 4Mi) with headroom, for a local lab.

## Why both API replicas shared a worker

Observed during `kubectl rollout restart deployment/api`: the new ReplicaSet's first Pod was placed while old-revision Pods still matched the constraint's `labelSelector`, so the scheduler counted them and the placement satisfied `maxSkew: 1`. The second new Pod was placed the same way. When the old Pods then terminated, both new Pods remained on `kubernetes-lab-worker` (skew 2). The scheduler evaluates spread only when placing a Pod and never rebalances. Adding `matchLabelKeys: [pod-template-hash]` makes each revision's Pods count only against each other. After that change both replicas landed on different workers.

## Metrics Server

`k8s/metrics-server/components.yaml` is the vendored upstream v0.9.1 manifest. A Kustomize patch adds `--kubelet-insecure-tls` because kind kubelets use self-signed certificates (acceptable only for this local cluster).

```bash
./scripts/install-metrics-server.sh
kubectl top nodes
kubectl top pods -n kubernetes-lab
```

## HPA and deployment safety

The `api` Deployment manifest omits `spec.replicas`, so `kubectl apply` leaves HPA-managed scale alone. `deploy-app.sh` removes the old `replicas` entry from the last-applied annotation once, otherwise the first apply would reset the Deployment to 1.

## Scripts

| Script | Purpose |
| --- | --- |
| `scripts/install-metrics-server.sh` | Install and wait for the Metrics API |
| `scripts/load-test-hpa.sh` | Temporary load Pod, assert scale-up and scale-down, report failed requests |
| `scripts/verify-resources.sh` | Resources, Metrics API, HPA, scheduling, throttling and OOMKilled demos in namespace `resource-demo` |
| `scripts/cleanup-resources.sh` | Remove the load Pod and demo namespace (`--metrics-server` also removes Metrics Server) |

Inspection: `kubectl describe hpa api`, `kubectl get events --sort-by=.lastTimestamp`, `kubectl get pods -o wide`.

## Caveats

CPU utilization is relative to the request, so a low request makes scaling sensitive. The kind nodes share one host, so scaling here proves the control loop, not real capacity. Metrics Server data is a short-lived view, not monitoring.
