# Kubernetes application deployment

## Architecture

```mermaid
flowchart TB
    Local[Local browser or curl] -->|kubectl port-forward| APIService[Service api:8000]
    APIService --> API1[FastAPI replica]
    APIService --> API2[FastAPI replica]
    API1 & API2 -->|DATABASE_URL| PGService[Service postgres:5432]
    API1 & API2 -->|REDIS_URL| RedisService[Service redis:6379]
    PGService --> PG[StatefulSet postgres-0]
    RedisService --> Redis[Redis Deployment]
    PG --> PVC[PVC postgres-data-postgres-0]
    PVC --> PV[local-path PersistentVolume]
```

## Deployment versus StatefulSet

FastAPI Pods are interchangeable: a Service can send a request to either replica, and replacing a Pod loses no application state. A Deployment manages those replicas and also manages Redis for this deliberately non-persistent cache exercise.

PostgreSQL needs its storage to follow its stable identity. The StatefulSet creates `postgres-0` and binds it consistently to `postgres-data-postgres-0`. Replacing the Pod reattaches the same claim.

## PersistentVolume and PersistentVolumeClaim

The claim asks for 1 Gi of `ReadWriteOnce` storage from kind's `standard` StorageClass. The local-path provisioner creates the matching PersistentVolume. The Pod mounts the claim at PostgreSQL's data directory.

The PVC survives StatefulSet deletion and the targeted cleanup script. It is deleted only by an explicit PVC or cluster deletion. In kind, that persistence demonstrates Kubernetes storage mechanics but is not production durability: the data remains tied to a local node container without replication or backup.

## Configuration and Secrets

`app-config` stores the application name, environment, and Redis URL. `app-secrets` is generated from `k8s/app/secret.env`, which is ignored by Git and created with mode `600`.

Generate it without printing values:

```bash
./scripts/generate-app-secret.sh
git check-ignore k8s/app/secret.env
```

Deleting `secret.env` and regenerating it changes the database password. Do not rotate it against an initialized PostgreSQL volume without planning the corresponding database credential change.

## Build and deploy

```bash
./scripts/build-app-image.sh
./scripts/deploy-app.sh
./scripts/verify-app.sh
```

The build script loads `kubernetes-lab-app:0.1.0` directly into each kind node. `imagePullPolicy: IfNotPresent` lets kubelet use that local image.

## Service discovery

Within `kubernetes-lab`, short Service names resolve through CoreDNS:

- `api` → the FastAPI ClusterIP and two endpoints
- `redis` → the Redis ClusterIP and one endpoint
- `postgres` → the PostgreSQL headless Service and stable StatefulSet endpoint

The full API name is `api.kubernetes-lab.svc.cluster.local`. Pod IPs and ClusterIPs are runtime details and must not be embedded in configuration.

## Verification

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get pods,services,pvc -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get endpointslices -o wide
./scripts/verify-postgres-persistence.sh
```

To confirm both API replicas share Redis, execute one local request in each Pod and observe consecutive counter values. The learning log records the verified result without relying on fixed Pod names.

## Targeted cleanup

```bash
./scripts/cleanup-app.sh
```

Cleanup removes only the named application HorizontalPodAutoscaler, Deployments, StatefulSet, Services, ConfigMap, and Secret. It preserves the shared namespace, local Secret input, and PostgreSQL PVC. Removing persistent data requires a separate, explicit PVC deletion.
