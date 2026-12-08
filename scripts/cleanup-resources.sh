#!/usr/bin/env bash
# Removes only Phase 6 disposable objects. Pass --metrics-server to also remove it.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly DEMO_NAMESPACE="resource-demo"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  delete pod load-generator --ignore-not-found --wait=true
kubectl --context "${CONTEXT}" delete namespace "${DEMO_NAMESPACE}" --ignore-not-found --wait=true

if [[ "${1:-}" == "--metrics-server" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  kubectl --context "${CONTEXT}" delete -k "${SCRIPT_DIR}/../k8s/metrics-server" --ignore-not-found
fi
echo "Phase 6 disposable workloads removed; application, HPA, and PostgreSQL PVC were preserved."
