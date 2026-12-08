#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SECRET_FILE="${REPOSITORY_ROOT}/k8s/app/secret.env"

command -v jq >/dev/null 2>&1 || { echo "Required command not found: jq (brew install jq)" >&2; exit 1; }

if [[ ! -f "${SECRET_FILE}" ]]; then
  "${SCRIPT_DIR}/generate-app-secret.sh"
fi

# The HPA owns api replicas, so the manifest omits spec.replicas. A Deployment
# first applied with replicas would otherwise be reset to 1 by the next apply
# (three-way merge deletes the field). Drop it from last-applied once.
last_applied="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get deployment api --ignore-not-found \
  -o go-template='{{index .metadata.annotations "kubectl.kubernetes.io/last-applied-configuration"}}' 2>/dev/null || true)"
if [[ -n "${last_applied}" ]] && jq -e '.spec.replicas' <<<"${last_applied}" >/dev/null; then
  kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" annotate deployment api --overwrite \
    "kubectl.kubernetes.io/last-applied-configuration=$(jq -c 'del(.spec.replicas)' <<<"${last_applied}")"
fi

kubectl --context "${CONTEXT}" apply -f "${REPOSITORY_ROOT}/k8s/core/00-namespace.yaml"
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  apply -k "${REPOSITORY_ROOT}/k8s/app"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status statefulset/postgres --timeout=240s
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status deployment/redis --timeout=180s
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status deployment/api --timeout=180s
