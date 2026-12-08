#!/usr/bin/env bash
# Rolls the api Deployment back to the previous revision, or to <revision>.
# Usage: rollback.sh [revision]
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }

if [[ -n "${1:-}" ]]; then
  k rollout undo deployment/api --to-revision="$1"
else
  k rollout undo deployment/api
fi
# Right after an undo, `rollout status` can still see the stale ProgressDeadlineExceeded
# condition and fail at once (seen on CI runners). Retry until the controller catches up.
deadline=$((SECONDS + 150))
until k rollout status deployment/api --timeout=30s; do
  ((SECONDS < deadline)) || { echo "Rollback did not complete within 150s" >&2; exit 1; }
  sleep 3
done
k rollout history deployment/api
