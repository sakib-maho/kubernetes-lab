#!/usr/bin/env bash
set -euo pipefail

readonly CLUSTER_NAME="kubernetes-lab"
readonly CONTEXT="kind-${CLUSTER_NAME}"
readonly CHECK_POD="cluster-network-check"

cleanup() {
  if ! kubectl --context "${CONTEXT}" delete pod "${CHECK_POD}" \
    --namespace default --ignore-not-found --wait=false; then
    echo "Warning: could not remove verification pod ${CHECK_POD}." >&2
  fi
}
trap cleanup EXIT

kubectl config get-contexts "${CONTEXT}" >/dev/null
kubectl --context "${CONTEXT}" wait --for=condition=Ready nodes --all --timeout=180s
kubectl --context "${CONTEXT}" wait \
  --namespace kube-system \
  --for=condition=Ready pods --all --timeout=180s

echo "API server readiness:"
kubectl --context "${CONTEXT}" get --raw='/readyz?verbose'

echo "Nodes:"
kubectl --context "${CONTEXT}" get nodes -o wide

echo "System pods:"
kubectl --context "${CONTEXT}" get pods --namespace kube-system -o wide

kubectl --context "${CONTEXT}" run "${CHECK_POD}" \
  --namespace default \
  --image busybox:1.36.1 \
  --restart Never \
  --command -- sleep 300
kubectl --context "${CONTEXT}" wait \
  --namespace default \
  --for=condition=Ready "pod/${CHECK_POD}" --timeout=120s

echo "Cluster DNS lookup:"
kubectl --context "${CONTEXT}" exec --namespace default "${CHECK_POD}" -- \
  nslookup kubernetes.default.svc.cluster.local

echo "Pod-to-Service connectivity on kubernetes.default.svc:443:"
kubectl --context "${CONTEXT}" exec --namespace default "${CHECK_POD}" -- \
  nc -z -w 5 kubernetes.default.svc 443
