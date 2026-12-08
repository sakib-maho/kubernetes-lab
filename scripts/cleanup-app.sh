#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete hpa api --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete deployment api redis --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete statefulset postgres --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete service api redis postgres --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete configmap app-config --ignore-not-found
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete secret app-secrets --ignore-not-found

echo "Application workloads removed; namespace and PostgreSQL PVC were preserved."
