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
k rollout status deployment/api --timeout=150s
k rollout history deployment/api
