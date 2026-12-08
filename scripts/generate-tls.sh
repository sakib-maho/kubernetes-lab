#!/usr/bin/env bash
# Generates an untracked self-signed certificate and the lab-tls Secret.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly TLS_DIR="${SCRIPT_DIR}/../k8s/ingress/tls"

command -v openssl >/dev/null || { echo "Required command not found: openssl" >&2; exit 1; }
umask 077
mkdir -p "${TLS_DIR}"
if [[ ! -f "${TLS_DIR}/tls.key" ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 \
    -keyout "${TLS_DIR}/tls.key" -out "${TLS_DIR}/tls.crt" \
    -subj "/CN=app.kubernetes.local" \
    -addext "subjectAltName=DNS:app.kubernetes.local,DNS:api.kubernetes.local" 2>/dev/null
  echo "Generated self-signed certificate (valid 30 days)."
fi
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" create secret tls lab-tls \
  --cert "${TLS_DIR}/tls.crt" --key "${TLS_DIR}/tls.key" \
  --dry-run=client -o yaml | kubectl --context "${CONTEXT}" apply -f - >/dev/null
echo "TLS Secret lab-tls applied."
