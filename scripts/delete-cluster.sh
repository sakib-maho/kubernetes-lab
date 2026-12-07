#!/usr/bin/env bash
set -euo pipefail

readonly CLUSTER_NAME="kubernetes-lab"

if ! command -v kind >/dev/null 2>&1; then
  echo "Required command not found: kind" >&2
  exit 1
fi

if ! kind get clusters | grep -Fxq "${CLUSTER_NAME}"; then
  echo "Cluster ${CLUSTER_NAME} does not exist; nothing to delete."
  exit 0
fi

kind delete cluster --name "${CLUSTER_NAME}"
