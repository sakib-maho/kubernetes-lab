#!/usr/bin/env bash
# Rolls the api Deployment to kubernetes-lab-app:<version> with a bounded wait.
# Usage: release.sh <version> [--rollback-on-failure]
# On failure it prints diagnostics and exits 1; the previous ReplicaSet keeps serving.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly VERSION="${1:?usage: release.sh <version> [--rollback-on-failure]}"
readonly TIMEOUT="${RELEASE_TIMEOUT:-150s}"
k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }

k set image deployment/api "api=kubernetes-lab-app:${VERSION}" >/dev/null
k annotate deployment/api --overwrite "kubernetes.io/change-cause=release ${VERSION}" >/dev/null
if k rollout status deployment/api --timeout="${TIMEOUT}"; then
  echo "Release ${VERSION} complete."
  exit 0
fi
echo "Release ${VERSION} did not complete within ${TIMEOUT}." >&2
k get pods -l app.kubernetes.io/name=api >&2 || true
k get events --sort-by=.lastTimestamp 2>/dev/null | tail -6 >&2 || true
if [[ "${2:-}" == "--rollback-on-failure" ]]; then
  echo "Rolling back..." >&2
  k rollout undo deployment/api >/dev/null
  k rollout status deployment/api --timeout=150s >&2
fi
exit 1
