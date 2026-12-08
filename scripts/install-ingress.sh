#!/usr/bin/env bash
# Installs Traefik v3.8.1 (static manifests, ClusterIP only) and the lab Ingress.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

"${SCRIPT_DIR}/generate-tls.sh"
kubectl --context "${CONTEXT}" apply -k "${REPOSITORY_ROOT}/k8s/ingress"
kubectl --context "${CONTEXT}" --namespace traefik rollout status deployment/traefik --timeout=180s
echo "Ingress ready. Access with ./scripts/verify-ingress.sh or:"
echo "  kubectl -n traefik port-forward --address 127.0.0.1 service/traefik 8080:80 8443:443"
