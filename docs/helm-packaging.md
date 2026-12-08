# Helm packaging

Chart: [`helm/kubernetes-lab`](../helm/kubernetes-lab) (Helm 4). It templates the same workloads as `k8s/app` (FastAPI, PostgreSQL, Redis, Services, ConfigMap, HPA, probes, resources) plus an optional Ingress and the data-tier NetworkPolicies. Traefik and Metrics Server stay separately managed (`scripts/install-ingress.sh`, `scripts/install-metrics-server.sh`).

## Ownership

| Thing | Owner |
|---|---|
| `kubernetes-lab` namespace (Kustomize manifests, Ingress `lab-app`, `app-secrets`, `postgres-data-postgres-0`) | Kustomize scripts. Helm never adopts it (`--take-ownership` is not used). |
| Helm releases | Only the disposable `helm-test` namespace, via `scripts/verify-helm.sh`. |
| Secret with credentials | You. The chart takes `existingSecret` (name only) and never renders a Secret. |
| PostgreSQL PVC | The StatefulSet's `volumeClaimTemplates`, not Helm: `helm uninstall` leaves it unless `postgres.persistence.whenDeleted=Delete`, which makes the StatefulSet delete it. |
| Replicas of the API | The HPA when `autoscaling.enabled=true` (the Deployment omits `spec.replicas`). |

## Install

```bash
# 1. Secret with POSTGRES_DB, POSTGRES_USER, POSTGRES_PASSWORD, DATABASE_URL.
#    DATABASE_URL host must be <fullname>-postgres, e.g. lab-kubernetes-lab-postgres for release "lab".
kubectl -n my-ns create secret generic lab-db --from-literal=... 
# 2. Install (Helm 4: --rollback-on-failure implies --wait)
helm install lab helm/kubernetes-lab -n my-ns --set existingSecret=lab-db --rollback-on-failure
helm test lab -n my-ns --logs
```

Package: `helm package helm/kubernetes-lab -d dist` (`dist/` is git-ignored).

## Configuration

See [`values.yaml`](../helm/kubernetes-lab/values.yaml); [`values.schema.json`](../helm/kubernetes-lab/values.schema.json) rejects wrong types/ranges. Common overrides:

| Value | Effect |
|---|---|
| `existingSecret` (required) | Secret name for credentials |
| `image.tag` | Application image; empty = chart `appVersion` |
| `api.resources`, `postgres.resources`, `redis.resources` | requests/limits |
| `autoscaling.*` / `api.replicas` | HPA bounds; `api.replicas` only applies when autoscaling is disabled |
| `postgres.persistence.{enabled,size,storageClass,whenDeleted}` | storage; `enabled=false` uses `emptyDir` |
| `ingress.{enabled,className,hosts,tls.secretName}` | Ingress; TLS Secret must already exist |
| `networkPolicy.enabled` | only this release's API Pods may reach PostgreSQL/Redis |

Ingress caveat: the lab's Traefik watches only `kubernetes-lab`, so the Ingress template was validated (render + server-side dry-run) but not served in `helm-test`.

## Kubernetes compatibility

`kubeVersion: ">=1.30.0-0"` in `Chart.yaml` is a declared minimum (the chart uses `matchLabelKeys` and `nodeTaintsPolicy` topology spread fields). It is **not tested**: every verification so far ran on kind with Kubernetes 1.37.0 only.

## Chart version vs appVersion

`version` (0.1.0) versions the chart (templates/values). `appVersion` (0.2.0) is the default image tag. Upgrading with `--set image.tag=0.3.0` changes the running application but `helm history` still shows APP VERSION 0.2.0, because it reads `Chart.yaml`. Bump `appVersion` when you cut a chart for a new application release.

## Release history, rollback, failure

`helm history`, `helm status`, `helm rollback <rev>` and `helm uninstall` were exercised by `scripts/verify-helm.sh`. A rollback creates a *new* revision ("Rollback to N"). `--rollback-on-failure` (Helm 4, replaces `--atomic`) restores the last good revision after a failed upgrade; without it a failed upgrade leaves status `failed` until `helm rollback`. As in Phase 8, a rollback restores templates and values only, not database schema.

## Verification and cleanup

```bash
./scripts/verify-helm.sh     # needs images 0.2.0 and 0.3.0 (scripts/build-app-image.sh)
# both scripts honour HELM_TEST_NAMESPACE (default helm-test)
./scripts/cleanup-helm.sh    # removes only helm-test (label-checked), incl. its PVC
```
