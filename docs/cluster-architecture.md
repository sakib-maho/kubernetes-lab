# Local cluster architecture

## Topology

```mermaid
flowchart TB
    subgraph Docker[Docker Desktop]
        CP[Control-plane node]
        W1[Worker node 1]
        W2[Worker node 2]
    end
    Kubectl[kubectl] -->|Kubernetes API| CP
    CP -->|schedules workloads| W1
    CP -->|schedules workloads| W2
    W1 <-->|kindnet Pod network| W2
    CP <-->|kindnet Pod network| W1
```

kind uses Docker containers as Kubernetes nodes. This lab uses three containers: one control-plane node and two workers. It is intentionally not highly available—the single control plane keeps local resource use reasonable while the two workers make scheduling and node-failure exercises meaningful.

## Control plane

The control-plane node runs:

- **kube-apiserver** — the API used by kubectl and every controller.
- **etcd** — the cluster's state store.
- **kube-scheduler** — selects a node for each unscheduled Pod.
- **kube-controller-manager** — reconciles actual state toward declared state.

Do not treat the control-plane container as a place to edit configuration manually. Declare resources through the Kubernetes API so changes are reproducible.

## Worker nodes

The workers run kubelet, kube-proxy, a container runtime, and application Pods. A Deployment can distribute replicas across these nodes, and later exercises will show what happens when a worker becomes unavailable.

## Namespaces

The initial namespaces are:

- `default` — the default home for resources when no namespace is specified.
- `kube-system` — Kubernetes system components such as CoreDNS.
- `kube-public` — generally readable cluster information.
- `kube-node-lease` — node heartbeat Lease objects.
- `local-path-storage` — kind's local dynamic storage provisioner.

Namespaces scope resource names and support policy boundaries. They do not provide the isolation of separate clusters by themselves.

## Essential kubectl commands

```bash
# Confirm which cluster kubectl will change.
kubectl config current-context

# Inspect nodes, namespaces, and workloads.
kubectl get nodes -o wide
kubectl get namespaces
kubectl get pods --all-namespaces -o wide

# Focus on system components.
kubectl get pods --namespace kube-system

# Inspect a resource and recent events when troubleshooting.
kubectl describe pod POD_NAME --namespace NAMESPACE
kubectl get events --all-namespaces --sort-by=.metadata.creationTimestamp

# Read logs from a Pod or a named container.
kubectl logs POD_NAME --namespace NAMESPACE
kubectl logs POD_NAME --container CONTAINER_NAME --namespace NAMESPACE

# Check the API server directly.
kubectl get --raw='/readyz?verbose'
```

Most kubectl commands follow `kubectl VERB RESOURCE [NAME]`. Read commands such as `get`, `describe`, and `logs` are safe starting points. Commands such as `apply`, `delete`, `scale`, and `rollout` change cluster state and should target an explicit context and namespace in scripts.
