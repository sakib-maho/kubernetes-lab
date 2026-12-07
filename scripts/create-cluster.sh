#!/usr/bin/env bash
set -euo pipefail

readonly CLUSTER_NAME="kubernetes-lab"
readonly NODE_IMAGE="kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

for command_name in docker kind kubectl; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command not found: ${command_name}" >&2
    exit 1
  fi
done

if ! docker info >/dev/null 2>&1; then
  echo "Docker is not ready. Start Docker Desktop and retry." >&2
  exit 1
fi

if kind get clusters | grep -Fxq "${CLUSTER_NAME}"; then
  echo "Cluster ${CLUSTER_NAME} already exists; leaving it unchanged."
  exit 0
fi

kind create cluster \
  --name "${CLUSTER_NAME}" \
  --config "${REPOSITORY_ROOT}/kind/cluster.yaml" \
  --image "${NODE_IMAGE}" \
  --wait 180s

kubectl config use-context "kind-${CLUSTER_NAME}"
kubectl wait --for=condition=Ready nodes --all --timeout=180s
kubectl get nodes -o wide
