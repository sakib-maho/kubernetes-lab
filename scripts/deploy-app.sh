#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SECRET_FILE="${REPOSITORY_ROOT}/k8s/app/secret.env"

if [[ ! -f "${SECRET_FILE}" ]]; then
  "${SCRIPT_DIR}/generate-app-secret.sh"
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
