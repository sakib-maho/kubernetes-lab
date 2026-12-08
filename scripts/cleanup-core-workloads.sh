#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete pod standalone-pod --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete deployment core-web --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete service core-web --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete configmap core-config --ignore-not-found

echo "Core exercise resources removed; namespace ${NAMESPACE} was preserved."
