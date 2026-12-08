# Core workloads practice

All commands use an explicit context and namespace so the target is visible before cluster state changes.

## Resource relationships

```mermaid
flowchart LR
    ConfigMap[ConfigMap core-config] -->|environment + file| Deployment
    Deployment --> ReplicaSet
    ReplicaSet --> Pod1[NGINX Pod]
    ReplicaSet --> Pod2[NGINX Pod]
    Service[ClusterIP Service core-web] -->|label selector| Pod1
    Service -->|label selector| Pod2
    EndpointSlice[EndpointSlice] -->|ready addresses| Pod1
    EndpointSlice -->|ready addresses| Pod2
```

The standalone Pod manifest is not part of the Kustomize base. Apply and delete it separately to contrast an unmanaged Pod with Deployment reconciliation.

## Apply and inspect

```bash
kubectl --context kind-kubernetes-lab apply -f k8s/core/00-namespace.yaml
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab apply -k k8s/core
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab apply -f k8s/core/02-standalone-pod.yaml
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get all -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab describe deployment core-web
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get events --sort-by=.metadata.creationTimestamp
```

`get` summarizes current state. `describe` combines specification, status, relationships, and recent events. Events explain scheduling and image-pull decisions but are retained only temporarily.

## Configuration

```bash
POD_NAME=$(kubectl --context kind-kubernetes-lab --namespace kubernetes-lab \
  get pods -l app.kubernetes.io/name=core-web \
  -o jsonpath='{.items[0].metadata.name}')

kubectl --context kind-kubernetes-lab --namespace kubernetes-lab exec "$POD_NAME" -- printenv LAB_MESSAGE
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab exec "$POD_NAME" -- cat /etc/lab/app.properties
```

The environment variable comes from one ConfigMap key. The mounted directory exposes `app.properties` as a file.

## Scale and recover

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab scale deployment/core-web --replicas=3
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab rollout status deployment/core-web
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get pods -l app.kubernetes.io/name=core-web -o wide

kubectl --context kind-kubernetes-lab --namespace kubernetes-lab scale deployment/core-web --replicas=2
```

The manifest remains the source of truth at two replicas. Manual scaling is an exercise; reapplying the manifest also restores two.

The hard spread rule uses `nodeTaintsPolicy: Honor`. The control-plane node has an untolerated `NoSchedule` taint, so it is excluded from skew calculation and the three replicas can be distributed `2,1` across the two eligible workers while satisfying `maxSkew: 1`.

Delete one Deployment-managed Pod and watch its ReplicaSet restore the count:

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab delete pod POD_NAME
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get pods --watch
```

Press `Ctrl-C` after the replacement becomes Ready.

## Service discovery

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get service core-web -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get endpointslices \
  -l kubernetes.io/service-name=core-web -o wide
./scripts/verify-core-workloads.sh
```

The verification script creates a temporary BusyBox Pod, resolves `core-web.kubernetes-lab.svc.cluster.local`, requests the Service, and removes the Pod.

## Logs and port forwarding

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab logs deployment/core-web --tail=20
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab port-forward service/core-web 18080:80
```

In another terminal, open `http://127.0.0.1:18080` or run `curl http://127.0.0.1:18080`. Port forwarding exists only while the kubectl process runs.

## Clean temporary resources

```bash
./scripts/cleanup-core-workloads.sh
```

The cleanup script names only the standalone Pod, `core-web` Deployment and Service, and `core-config` ConfigMap. It never deletes the shared namespace, persistent volumes, or future application resources.
