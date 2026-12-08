#!/usr/bin/env bash
# Applies data-tier NetworkPolicies only after enforcement is proven.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"${SCRIPT_DIR}/verify-security.sh" netpol
kubectl --context "${CONTEXT}" apply -k "${SCRIPT_DIR}/../k8s/security"
echo "NetworkPolicies applied."
