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

## Phase 3 — Kubernetes core workloads

### Concepts

- A standalone Pod has no controller. Deleting it is final; Kubernetes does not recreate it.
- A Deployment owns a ReplicaSet, which continuously reconciles the desired replica count. Deleting a managed Pod therefore creates a replacement.
- A ClusterIP Service selects Pods by label and provides a stable virtual IP and DNS name while Pod IPs change.
- EndpointSlices contain the ready Pod addresses selected by a Service.
- A ConfigMap can supply individual environment variables and mounted files. Environment values are captured when a container starts; mounted ConfigMap files can update after propagation delay.

### Commands practiced

```bash
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get all -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab describe pod standalone-pod
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab logs standalone-pod
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab exec standalone-pod -- printenv LAB_MESSAGE
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab port-forward service/core-web 18080:80
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get events --sort-by=.metadata.creationTimestamp
```

### Exercises and observed results

Verified on 2026-12-07 (Asia/Tokyo):

- The standalone BusyBox Pod reached `Running` on `kubernetes-lab-worker`. Its logs and an `exec` command showed the ConfigMap environment value and mounted `app.properties` file.
- The NGINX Deployment reached `2/2` Ready with one replica on each worker.
- Scaling to three initially failed with `didn't match pod topology spread constraints`. Three replicas across two workers can satisfy `maxSkew: 1`, so replica count was not the cause.
- Investigation showed that an omitted `nodeTaintsPolicy` behaves as `Ignore`. The tainted control-plane hostname was therefore included as an empty topology domain even though the Pod could not schedule there. The prospective counts were `2,1,0`, producing skew 2.
- Setting `nodeTaintsPolicy: Honor` excluded the control plane because the Pod does not tolerate its `NoSchedule` taint. The original hard `DoNotSchedule` rule then allowed the valid `2,1` worker distribution.
- Deleting `core-web-6c5474d876-4sw9v` caused the ReplicaSet to create `core-web-6c5474d876-x5llq`; the final two replicas were Ready on different workers.
- Service selector `app.kubernetes.io/name=core-web` produced two ready endpoints: `10.244.1.4` and `10.244.2.6` at the time of verification.
- `core-web.kubernetes-lab.svc.cluster.local` resolved to ClusterIP `10.96.242.245`, and an in-cluster request returned the NGINX welcome page.
- Port-forwarding the Service to `127.0.0.1:18080` returned the same page and was then stopped.
- The standalone Pod and temporary Service-check Pod were deleted. The standalone Pod did not recover because it had no owning controller.

Pod and Service IPs are ephemeral evidence, not configuration; later runs may produce different addresses.

## Phase 4 — Full application deployment

### Concepts

- A Deployment is appropriate for interchangeable stateless replicas such as FastAPI and this non-persistent Redis exercise. A StatefulSet gives PostgreSQL a stable identity and stable claim association.
- A PersistentVolumeClaim requests storage. The kind `standard` StorageClass dynamically created a PersistentVolume backed by local-path storage on a kind node.
- Services decouple stable names from changing Pod IPs. FastAPI connects to `postgres:5432` and `redis:6379` inside the namespace.
- ConfigMaps hold non-sensitive settings. The database password and connection URL are generated locally into an ignored file and become a Kubernetes Secret during Kustomize rendering.

### Commands practiced

```bash
./scripts/build-app-image.sh
./scripts/generate-app-secret.sh
./scripts/deploy-app.sh
./scripts/verify-app.sh
./scripts/verify-postgres-persistence.sh
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get pods,services,pvc -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab get endpointslices -o wide
kubectl --context kind-kubernetes-lab --namespace kubernetes-lab port-forward service/api 18000:8000
```

### Verified results

Verified on 2026-12-08 (Asia/Tokyo):

- Built `kubernetes-lab-app:0.1.0` and loaded it into all three kind nodes without a registry.
- PostgreSQL 17.7 ran as `postgres-0`; its `postgres-data-postgres-0` claim was Bound with 1 Gi capacity and `ReadWriteOnce` access.
- Redis 8.2.3 ran as one Deployment replica.
- Two FastAPI replicas ran on different worker nodes and exposed two ready EndpointSlice addresses.
- The application readiness response reported both database and cache connected. `/api/database` returned `lab` and `/api/visits` incremented.
- Port-forward verification returned the frontend title, liveness, readiness, database, and Redis counter responses.
- A test row stored in PostgreSQL remained `survived-pod-restart` after deleting and recreating `postgres-0`; the PVC identity was unchanged.
- Calling `/api/visits` directly through the first and second FastAPI Pods returned consecutive counts `3` and `4`, proving shared Redis state.

### Failures and solutions

- BusyBox `nslookup api` resolved the namespace-qualified Service but exited nonzero after other search suffixes returned NXDOMAIN. Querying `api.kubernetes-lab.svc.cluster.local` made the verification deterministic.
- A zsh endpoint loop used `path` as its variable name, overwriting zsh's special command-search array. Renaming it to `endpoint` restored command lookup.

### kind storage limitation

The dynamically provisioned volume is local to this disposable kind cluster and node. Pod replacement preserves data, but deleting the PVC, node container, or cluster can remove it. This setup does not provide backups, replication, availability-zone resilience, or production-grade disaster recovery.

## Phase 5 — Health management

### Concepts

- Startup probes gate the other probes; readiness controls each EndpointSlice endpoint's `ready` condition (unready endpoints stay listed with `ready=false`); liveness controls container restarts.
- API liveness is dependency-free, so a PostgreSQL or Redis outage causes unreadiness rather than restarts.

### Commands

```bash
./scripts/verify-health.sh
kubectl -n kubernetes-lab get pods -o wide
kubectl -n kubernetes-lab get endpointslices -l kubernetes.io/service-name=api
kubectl -n kubernetes-lab get events --sort-by=.lastTimestamp
```

### Verified results

Verified on 2026-12-08 (Asia/Tokyo):

- Server-side dry-run accepted the manifests; `./scripts/verify-health.sh` completed with "Health verification passed." and the 4 unit tests passed.
- Scaling PostgreSQL to zero made both API Pods `READY=false` and left zero endpoints with `ready=true` in the `api` EndpointSlice, with API restart count unchanged at 0; restoring PostgreSQL returned both Pods and endpoints to ready without restarts.
- The same held separately for Redis.
- A liveness path forced to 404 produced `Liveness probe failed ... 404`, `Container api failed liveness probe, will be restarted`, and a restart count of 1 on the new Pod.
- A startup path forced to 404 produced `Container api failed startup probe, will be restarted`; the new Pod never became Ready while the two old Pods kept two ready endpoints.
- The PostgreSQL PVC UID (`c41146d5-…`) was unchanged and `verify-app.sh` passed afterwards. Redis is non-persistent, so its visit counter reset to 1 after Redis was rescheduled.
- Missing `secret.env` with the PVC present: `deploy-app.sh` exited 1 with recovery instructions; the restored file hash and PVC UID matched.

### Failures and solutions

- First script version counted restarts across all API Pods, so a previous test's restarted Pod gave a false pass. It now tracks only Pods whose `pod-template-hash` was absent before the patch.
- During rollout, readiness probe warnings (`connection refused`) appear while a container restarts; these are expected.

## Phase 6 — Resources and autoscaling

### Concepts

- Requests drive scheduling and HPA utilization; CPU limits throttle, memory limits kill.
- Topology spread is evaluated only at scheduling time and, without `matchLabelKeys: [pod-template-hash]`, counts old-revision Pods during a rollout.
- An HPA-managed Deployment must not set `spec.replicas` in its applied manifest.

### Verified results

Verified on 2026-12-08 (Asia/Tokyo):

- Observed `rollout restart`: the new Pods were scheduled while old Pods were counted, then the old Pods terminated, leaving both API Pods on `kubernetes-lab-worker`. After adding `matchLabelKeys`, the replicas were on different workers (see the unverified-cause note below).
- Metrics Server v0.9.1 (with `--kubelet-insecure-tls`) made `v1beta1.metrics.k8s.io` Available; `kubectl top nodes` and `top pods` returned data.
- Applying the manifests kept the Deployment at 2 replicas (sampled once per second during deploy) and the HPA reported `ScalingActive=True`.
- Load test, two runs: with 12 busybox workers hitting `/health/ready`, CPU reached about 346% of request; the HPA scaled 2 → 4 → 5 and later back 5 → 4 → 3 → 2 after load stopped (about 3.5 minutes with a 60 s scale-down window). All new replicas became ready endpoints, spread across both workers. Failed requests: 0 of 3934 (first run), 0 of 6258 (second run).
- HPA events showed `SuccessfulRescale` for each step.
- A 100m-limited busy loop showed `nr_throttled` equal to or near `nr_periods` in `cpu.stat` while `kubectl top` reported 100m and the Pod stayed running.
- A 48Mi-limited Pod allocating 200Mi ended with `reason=OOMKilled exitCode=137`.
- `verify-health.sh`, unit tests and `verify-app.sh` still passed with the HPA; the PostgreSQL PVC UID was unchanged.

### Failures and solutions

- The installed kubectl rejects `kubectl run --requests`; the load Pod runs without explicit resources.
- A first `FailedComputeMetricsReplicas` event ("did not receive metrics for targeted pods") appeared before metrics were scraped for new Pods; it cleared on its own.
- Test-script bugs fixed: HPA utilization printed as `cpu:` (awk column), an empty error file made `wc` fail, and the replica check matched Redis's `replicas`.

### Unverified-cause note

I confirmed the sequence (old Pods present at placement, both new Pods ended on one worker) by observation; the claim that the scheduler counted the old Pods is inferred from the constraint semantics, not from scheduler logs. The fix was confirmed by outcome.

### Phase 6 review follow-up

Verified on 2026-12-08 (Asia/Tokyo): `load-test-hpa.sh` now fails on any failed request and re-runs `deploy-app.sh` while scaled up; a run kept 5 replicas across the redeploy (5 → 5) with 0 of 4826 requests failed. Server-side dry-run of `k8s/app` passed. `cleanup-app.sh` now deletes the HPA; that change was syntax-checked only, not executed. jq is documented as a prerequisite.

## Phase 7 — Traffic management and security

### Concepts

- Ingress routes by host and path to Services; the controller is separate software and the IngressClass selects it.
- Mounted Secrets refresh in place; env-var Secrets do not. NetworkPolicy objects are inert unless the CNI enforces them.

### Verified results

Verified on 2026-12-08 (Asia/Tokyo):

- ingress-nginx is archived; Traefik v3.8.1 was installed from static manifests as a ClusterIP Service. No official Kubernetes version matrix was found for Traefik, F5 NGINX or HAProxy (F5's specifications page was unreachable), so compatibility on v1.37 rests on the passing checks below.
- `verify-ingress.sh` passed through a loopback port-forward: frontend, `/health/ready` and `/api/*` returned 200 on the app host; the API host served `/api` and `/docs` (200) and returned 404 for `/` and `/health/ready`; unknown hosts returned 404; HTTPS with the generated certificate verified and returned 200.
- Secret demo: a random disposable value matched between env and volume; after rotation the volume updated without a restart while the env var did not until the Pod was recreated; `app-secrets` resourceVersion was unchanged.
- DNS: Services resolved to ClusterIPs and headless `postgres` to the Pod IP; EndpointSlices listed the Pod addresses.
- RBAC: `pod-reader` could list/get Pods in its namespace; deletes, creates, Secrets, other namespaces and nodes were denied by `kubectl auth can-i`, and real token requests returned 200 / 403 / 403.
- NetworkPolicy: kindnet (`kindest/kindnetd:v20260820-69b56db7`) enforced a test policy (denied client blocked). With data-tier policies applied, an unlabeled Pod could not reach Redis or PostgreSQL while an API Pod could.
- After all changes: 4 unit tests, `verify-app.sh`, `verify-health.sh`, `load-test-hpa.sh` (0 of 5151 requests failed, redeploy kept 5 replicas), `verify-resources.sh` and `verify-ingress.sh` passed; the PostgreSQL PVC UID was unchanged. Server-side dry-run passed for `k8s/app`, `k8s/ingress` and `k8s/security`.

### Failures and solutions

- HTTPS returned 404 until `--entrypoints.websecure.http.tls=true` was added to Traefik.
- Server-side dry-run of `k8s/ingress` fails before the first install because the `traefik` namespace does not exist yet; validated after install.
- `kubectl apply` on a Secret created imperatively warned about a missing annotation; rotation now uses `replace`.

### Phase 7 review follow-up

Verified on 2026-12-08 (Asia/Tokyo):

- Traefik now watches only `kubernetes-lab`, with a namespaced Role plus a ClusterRole limited to IngressClasses and Nodes. As the `traefik` ServiceAccount, `can-i` allowed Ingress/Secrets in `kubernetes-lab` and denied Ingress in `default`, Secrets in `kube-system`, Ingress updates and Pods. `verify-ingress.sh` (HTTP, HTTPS, host/path routing) passed with no Forbidden log lines. With `disableClusterScopeResources=true` Traefik returned 404 for the Ingress, so that option was rejected.
- `generate-tls.sh` rejected, with exit 1 and no cluster change: a certificate expiring within the configured window, a mismatched key, and non-certificate files. `--regenerate` backed up the invalid files and issued a new pair. An already-expired certificate was not tested separately (the `-checkend 0` branch is untested).
- The RBAC demo now verifies the API server with the mounted CA (Python `ssl` in the application image) and still returned 200 / 403 / 403.
- `cleanup-security.sh --policies --ingress` initially failed on mixed `resource/name` syntax; after the fix it removed the policies, Ingress, `lab-tls`, Traefik and its RBAC. I reinstalled via `install-ingress.sh` and `install-security.sh`, and all Phase 7 verification scripts passed again.
- Docker Desktop had stopped; after restarting it the kind nodes came back and all Pods recovered (restart counts 1, data and PVC intact).
- A mistake: testing `generate-tls.sh` against temporary directories overwrote the cluster Secret `lab-tls` with a test certificate; it was reapplied from the real files.

## Phase 8 — Release management

### Concepts

- `maxUnavailable: 0` + `maxSurge: 1` keeps every old Pod until a new Pod is Ready; a failed rollout therefore stalls instead of causing an outage.
- A failed rollout is reported (`ProgressDeadlineExceeded`) but not reverted; `kubectl rollout undo` is a deliberate action.
- Rollback reverts the Pod template only. It cannot reverse database schema changes (see `docs/release-management.md`).

### Verified results

Verified on 2026-12-08 (Asia/Tokyo). The traffic loop sent about 5 sequential requests per second through Traefik (loopback port-forward) to `/health/ready` and `/api/version`:

- Added `/api/version`; built and loaded `kubernetes-lab-app:0.2.0` and `0.3.0`; 5 unit tests passed. The Deployment now uses `RollingUpdate` (0/1), `progressDeadlineSeconds: 90`, `revisionHistoryLimit: 5`, `minReadySeconds: 5`; server-side dry-run passed.
- Final `verify-release.sh` run (the third run, passed): rolling update 0.2.0 → 0.3.0: 67 requests, 0 failed, 36 answered by 0.2.0 then 31 by 0.3.0; ready endpoints never below 2.
- Bad image tag: the new Pod reached `ErrImagePull`/`ImagePullBackOff`, the Deployment reported `Progressing=False (ProgressDeadlineExceeded)` with `Available=True`, 322 requests / 0 failed, 2 ready endpoints throughout. `kubectl rollout undo` restored 0.3.0.
- Invalid readiness probe (`/health/does-not-exist`): the new Pod ran but never became Ready (`Readiness probe failed: HTTP probe failed with statuscode: 404`); 328 requests / 0 failed, 2 ready endpoints. `rollout undo --to-revision=44` (the 0.2.0 ReplicaSet) restored version 0.2.0 and the original probe path; its measurement window (61 requests, 0 failed) includes some time before the version switched.
- After rollback: PostgreSQL marker row intact, PVC UID and `app-secrets` resourceVersion unchanged, replicas 2 → 2 and equal to the HPA's desired count. Overall 819 requests, 0 failed.
- Regression in the same session: `verify-app`, `verify-ingress`, `verify-resources`, `verify-health` and `load-test-hpa` (0 of 7745 failed; apply-based redeploy kept 5 replicas) passed.

### Limitations and failures

- One earlier full run of `verify-release.sh` failed: with the bad image tag, `ProgressDeadlineExceeded` was not seen within the script's 150 s wait. A manual repeat showed the condition after about 90 s, and the next full run passed. I did not find the cause of the single failure; the restore trap returned the Deployment to 0.2.0.
- HPA ownership during release was checked at the 2-replica minimum only; the scaled-up check is the existing `apply` redeploy at 5 replicas, not a rollout at 5.
- A sequential 5 req/s sampler cannot prove zero-downtime for brief gaps; 0 failed requests means none were observed.
- The first script version aborted before dropping its test table. The EXIT trap now drops `release_check` on success and failure and confirms with `to_regclass` that it is gone; verified absent after two passing runs.
- `kubectl rollout undo` warns that the `last-applied-configuration` annotation is not updated; the script restores the manifest with `kubectl apply` at the end.

### PR #8 review follow-ups

- `verify-release.sh` now counts any non-200 health response or missing `/api/version` as a failure and fails the run. Redis connectivity is checked explicitly (visit counter increments, `redis-cli ping` returns PONG) next to PostgreSQL.
- The stricter run exposed real failures that the earlier "0 failed of 819" run missed by luck: one run showed 2 sampled HTTP 502 responses (one at the end of the rolling update, one during rollback), consistent with Traefik still routing to a terminating Pod. I added a `preStop` `sleep 8` and `terminationGracePeriodSeconds: 30` to the API Pod. Two subsequent full runs: 795 and 810 sampled requests, 0 failed. Two clean runs reduce but do not prove the absence of the race; earlier "0 failed" statements apply to individual runs only.
- `verify-resources.sh` uses the image of the running API Deployment instead of `kubernetes-lab-app:0.1.0`.
- `generate-tls.sh` refuses a `TLS_DIR` override unless `--validate-only`, so tests cannot change Secret `lab-tls` (resourceVersion unchanged at 55572 during these checks).
- README no longer claims zero downtime.

## Phase 9: Helm packaging

Verified with `./scripts/verify-helm.sh` (Helm v4.3.3, one full passing run after fixing two script bugs: a pipefail/`grep -q` false failure and `test "$(cmd)"` evaluated only once).

- Chart `helm/kubernetes-lab` 0.1.0 / appVersion 0.2.0 reuses the `k8s/app` settings. `helm lint`, `helm template`, `helm install --dry-run=server` and a server-side dry-run of the rendered manifests pass. The schema rejected an invalid `pullPolicy` and CPU target 500; a missing `existingSecret` is rejected with a message. `helm package` produced `kubernetes-lab-0.1.0.tgz`.
- Isolation: namespace `helm-test` (labelled), Secret `lab-db` with random credentials, own PVC. `kubernetes-lab` PVC UID, `app-secrets` resourceVersion, API Deployment generation and Ingress resourceVersion were unchanged, and the original app has no Helm labels.
- `helm test` passed: API, database and Redis endpoints return 200; a non-API Pod is refused by both data-tier NetworkPolicies (enforced by kindnet).
- Secret handling: the password was absent from `helm get all`, values, and the stored release record; the chart renders no Secret.
- In-cluster traffic (Service, about 5 req/s sampled, sequential): `helm upgrade` 0.2.0 → 0.3.0: 84 requests, 0 failed; `helm rollback 1`: 81 requests, 0 failed; failed upgrade (missing image tag) with `--rollback-on-failure`: release recovered to `deployed` (revision 5 "Rollback to 3"), 270 requests, 0 failed; failed upgrade without it: status `failed` after a 60 s timeout, `helm rollback 3` recovered, 273 requests, 0 failed. These counts are from one run; a sequential sampler cannot prove zero downtime.
- HPA ownership: after `kubectl scale --replicas=3`, `helm upgrade` left 3 replicas (chart renders no `replicas`), and the HPA later returned it to 2. This checks one no-rollout upgrade, not an upgrade during autoscaling load.
- PVC retention: `helm uninstall` kept PVC `postgres-data-lab-kubernetes-lab-postgres-0` (same UID); reinstalling with the same release name reused it and the marker row survived. Cleanup deletes the namespace and so the PVC.
- Observed: `helm history` kept APP VERSION 0.2.0 after `--set image.tag=0.3.0` (appVersion comes from Chart.yaml).
- Not verified: serving the chart's Ingress (Traefik watches only `kubernetes-lab`); only rendered and server-side validated.

### Process notes

- PR #8 was merged before its review fixes were committed (my commit/push chain short-circuited); the fixes went in as PR #9, so this Helm work is PR #10, not #9.

## Phase 10: CI/CD

Workflow `.github/workflows/ci.yml` on free GitHub-hosted `ubuntu-24.04` runners. Results from real runs on PR #11:

- Green PR run [48071828399](https://github.com/sakib-maho/kubernetes-lab/actions/runs/48071828399): Static checks 25 s, Integration (kind) 13 min 45 s, failure exercises skipped (by design on PRs).
- Green manual dispatch with `failure_exercises=true` [48071831266](https://github.com/sakib-maho/kubernetes-lab/actions/runs/48071831266): Static 24 s, Integration 13 min 14 s, Failure exercises 14 min 20 s.
- Pre-PR review fixes (PR #10) were verified on the real runner too: all-worker image checks, strict release-record scan.

Failures CI exposed and fixed (none reproduced on the local Mac):
- `grep -q` on a pipe under `pipefail` made the worker image check fail intermittently (SIGPIPE); output is now captured first.
- `rollout status` immediately after `rollout undo` saw the stale `ProgressDeadlineExceeded` condition and failed; `rollback.sh` now retries within a 150 s bound.
- `verify-resources.sh` asserted HPA `ScalingActive` right after `verify-health` recreated Pods (no metrics yet); it now waits up to 120 s.
- `verify-security.sh` used a hard-coded `kubernetes-lab-app:0.1.0` image that CI never builds; it now uses the running API image.

Verified locally: `ci-diagnostics.sh` against the live cluster redacted 2 secret values across 16 files and the generated PostgreSQL password appeared in none of them. The upload path itself ran in the earlier failing runs (artifact step succeeded) but I did not download and inspect a CI artifact.

Limitations: runner timing varies and timing-sensitive checks may flake (three of the four fixes above were such races); Kubernetes compatibility is tested on 1.37.0 only; images are never pushed to a registry; Traefik and its images are pulled from public registries at run time; no required-status-check or branch-protection settings were changed; `shellcheck` runs at `--severity=error` only.

### PR #11 follow-ups (diagnostics)

- `ci-diagnostics.sh` now collects into a private temp dir, redacts, re-scans for every Secret value, and only then writes the upload directory; if Secrets cannot be listed (tested with a failing `kubectl` shim) or a leftover is found, the output directory is removed and the script exits non-zero. The workflow uploads only when that step succeeded.
- Controlled drill (workflow_dispatch `diagnostics_drill=true`, run 48076423334): a Pod logging a planted canary Secret, `DATABASE_URL` and the DB password was created and the job failed on purpose. I downloaded the real artifact (24 files): no `CANARY-` string, no password, no URL password; the log lines read `canary=[REDACTED] url=[REDACTED] pw=[REDACTED]`. Latest PR head passed CI (run 48076423846) before merge.

## Phase 11: failure recovery and troubleshooting

`scripts/troubleshoot.sh` (disposable namespace `troubleshoot-lab`), runbook in `docs/troubleshooting.md`. Each exercise reproduced the failure, inspected symptoms, identified the cause, fixed it and verified recovery.

Verified results:
- CI (workflow_dispatch with failure exercises, run 48142041692, all green): Static 18 s, Integration 13 min 12 s, Failure exercises 18 min 17 s, including all nine troubleshooting exercises. Worker stop: node NotReady about 50 s after `docker stop`, all 4 stateless replicas Ready on surviving nodes within about 17 s after that (toleration window set to 15 s), node Ready again 2 s after restart, original api/redis/postgres-0/traefik Ready afterwards.
- Local cluster: exercises 1-3 (crashloop, pending, selector), 4-6 (dns, missing-refs, pvc) and 7-8 (drain, pdb) passed. The worker-stop exercise (9) was run in CI only; I did not stop a worker of the local lab cluster.
- Drain exercise: 2 of 4 demo pods on the target worker were evicted and rescheduled; after uncordon, 4 of 8 pods used the node again. PDB exercise: `minAvailable: 3` of 3 blocked drain ("Cannot evict pod as it would violate the pod's disruption budget"); after switching to `maxUnavailable: 1` the drain completed. Lowest sampled ready count was 3 of 3 locally and 2 of 3 in CI (both within the budget).
- Every run compared PostgreSQL PVC UID, `app-secrets` resourceVersion, API Deployment generation and the `postgres-0` Pod UID before and after: unchanged. PostgreSQL's node is chosen as never-disturbed; disruption always targets another worker, and drains use `--pod-selector`. A credential scan of the tree found no application password outside the git-ignored `secret.env`.

Surprises and fixes:
- Kubernetes 1.37 often shows `STATUS Error` instead of `CrashLoopBackOff` between restarts; the exercise now checks the kubelet `Back-off restarting failed container` event.
- `kubectl logs --previous` failed on the CI runner ("unable to retrieve container logs") though it worked locally; the exercise uses the exit code and pod spec as evidence and shows logs only when available.
- `command: [true]` in YAML is a boolean and was rejected; quoted.
- `set -o pipefail` aborted a `kubectl get ... | tail` on a NotFound that was the expected symptom.
- My local sandbox's host clock jumped by minutes at times, which made wall-clock `SECONDS` deadlines expire early; waits in this script now count polls instead. It looked like cluster slowness until I compared node and host clocks.

Limitations: the worker-stop exercise briefly takes down any original workloads on that worker (API replica, Redis, Traefik) and is only run in CI automatically; timing-based exercises may be slower on busy runners; compatibility remains tested on Kubernetes 1.37.0 only.

## Phase 12: final project review

Verified on 2026-12-09 (Asia/Tokyo): 5 unit tests, Compose configuration, shell syntax, strict Helm lint/template, and server-side dry-run for the app, ingress and security overlays passed. The preserved cluster had three Ready nodes; FastAPI, PostgreSQL and Redis were Ready; every Service had ready endpoints; and the original 1 Gi PostgreSQL PVC remained Bound.

The repository review confirmed a public MIT-licensed repository with the intended description/topics, SHA-pinned third-party Actions, read-only CI permissions, non-root application image, scoped RBAC, data-tier NetworkPolicies and no tracked local Secret or TLS private-key input. `pip-audit` found one test-only advisory in pytest 9.0.2; after pinning 9.0.3, the audit reported no known vulnerabilities in the auditable Python packages. Docker Scout image CVE results were unavailable because the local CLI requires Docker Hub authentication, so image vulnerability status remains an explicit limitation. Production recommendations are documented separately and are not claimed as implemented. Fresh-checkout routine and extended CI results are recorded in the final pull request.

Extended CI run 48238307926 exposed a real Exercise 7 regression: `--pod-selector=exercise=troubleshoot` also selected the unmanaged `client` Pod left by an earlier exercise, so `kubectl drain` correctly refused to delete a Pod without a controller. The fix narrows the selector to `app=drain-demo` without `--force`. The exercise now deliberately keeps the broadly labelled standalone client present and verifies its UID is unchanged after the drain.

### Exercise 7 regression test

Run 48238307926 failed because the drain selector `exercise=troubleshoot` matched the standalone `client` Pod and `kubectl drain` refused ("cannot delete Pods that declare no controller ... troubleshoot-lab/client"), correctly; `--force` was deliberately not added. The drain now selects only `app=drain-demo`. A regression guard in the exercise creates an unmanaged `bystander` Pod carrying the broad label and pinned to the drain target (so it is always in scope), then verifies after the drain that its UID and node are unchanged, and that a server-side dry-run drain with the old broad selector is still refused naming that Pod. Passed locally against the live cluster.
