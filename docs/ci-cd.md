# CI/CD (GitHub Actions)

Workflow: [`.github/workflows/ci.yml`](../.github/workflows/ci.yml); shared cluster setup: [`.github/actions/lab-cluster`](../.github/actions/lab-cluster/action.yml). The workflow reuses the repository's own scripts; CI-only helpers are `scripts/ci-install-tools.sh` and `scripts/ci-diagnostics.sh`.

## Triggers and jobs

| Job | Runs on | Content |
|---|---|---|
| Static checks | every PR, push to `main`, manual | pytest; `bash -n` and `shellcheck --severity=error`; `helm lint --strict`; schema rejection test; `helm package` |
| Integration (kind) | every PR, push to `main`, manual | ephemeral 3-node kind cluster; versioned images 0.2.0 and 0.3.0; Metrics Server; Kustomize deploy; server-side validation; `verify-app`; `kubectl top`; Ingress + TLS; NetworkPolicy enforcement; `verify-release` (rolling update, bad image, bad probe, rollback); `verify-helm` (isolated install, `helm test`, upgrade, rollback, failed upgrade) |
| Failure exercises (kind) | push to `main`, or manual dispatch with `failure_exercises=true` | `verify-health` (outages, probe failures), `verify-resources` (throttle, OOMKilled), `load-test-hpa`, `verify-security all` |

Expensive/disruptive exercises are kept out of routine PR checks.

## Safety properties

- `permissions: contents: read`; no repository secrets are used; checkout uses `persist-credentials: false`.
- Third-party actions are pinned to full commit SHAs (comment shows the tag). Binaries (kind v0.33.0, kubectl v1.37.3, Helm v4.3.3) are downloaded with pinned SHA-256 checksums; the kind node image is pinned by digest in `scripts/create-cluster.sh`.
- Application credentials are generated inside the ephemeral runner (`generate-app-secret.sh`) and vanish with it. Nothing touches any persistent cluster; the CI cluster is created fresh each run.
- Every job and long step has `timeout-minutes`; `concurrency` cancels superseded runs of the same ref.
- On failure `scripts/ci-diagnostics.sh` uploads (7 days) node/pod/event/log/describe output. Secret objects are never dumped, every Secret value in the lab namespaces is scrubbed from the text, and URL passwords and `password=` pairs are masked.
- No image is pushed anywhere (no registry credentials); images are built and loaded into kind only.

## Limitations

See the learning log for measured results. Compatibility is tested on Kubernetes 1.37.0 only. Runner performance varies, so timing-based checks can flake; failures are diagnosed rather than retried automatically.
