#!/usr/bin/env bash
# Installs the pinned Metrics Server (v0.9.1, vendored in k8s/metrics-server).
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

kubectl --context "${CONTEXT}" apply -k "${REPOSITORY_ROOT}/k8s/metrics-server"
kubectl --context "${CONTEXT}" --namespace kube-system \
  rollout status deployment/metrics-server --timeout=120s
kubectl --context "${CONTEXT}" wait \
  --for=condition=Available apiservice/v1beta1.metrics.k8s.io --timeout=120s

deadline=$((SECONDS + 90))
until kubectl --context "${CONTEXT}" top nodes >/dev/null 2>&1; do
  if ((SECONDS >= deadline)); then
    echo "Metrics API returned no node metrics within 90s." >&2
    exit 1
  fi
  sleep 3
done
kubectl --context "${CONTEXT}" top nodes
echo "Metrics Server ready."
