#!/usr/bin/env bash
# Builds kubernetes-lab-app:<version> and loads it into every kind node.
# Usage: build-app-image.sh [version]   (default 0.2.0)
set -euo pipefail

readonly CLUSTER_NAME="kubernetes-lab"
readonly VERSION="${1:-0.2.0}"
readonly IMAGE="kubernetes-lab-app:${VERSION}"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

docker build --build-arg "APP_VERSION=${VERSION}" --tag "${IMAGE}" "${REPOSITORY_ROOT}"
kind load docker-image --name "${CLUSTER_NAME}" "${IMAGE}"

echo "Built and loaded ${IMAGE} into kind cluster ${CLUSTER_NAME}."
