#!/usr/bin/env bash
set -euo pipefail

readonly CLUSTER_NAME="kubernetes-lab"
readonly IMAGE="kubernetes-lab-app:0.1.0"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

docker build --tag "${IMAGE}" "${REPOSITORY_ROOT}"
kind load docker-image --name "${CLUSTER_NAME}" "${IMAGE}"

echo "Built and loaded ${IMAGE} into kind cluster ${CLUSTER_NAME}."
