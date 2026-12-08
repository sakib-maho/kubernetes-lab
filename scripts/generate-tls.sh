#!/usr/bin/env bash
# Creates (if absent) and validates the untracked self-signed certificate, then
# applies Secret lab-tls. Invalid material is never applied or overwritten
# silently: pass --regenerate to back it up and replace it.
# Environment: TLS_DIR (default k8s/ingress/tls), TLS_MIN_VALID_SECONDS (default 86400).
# Flag --validate-only checks the files and exits without touching the cluster.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly TLS_DIR="${TLS_DIR:-${SCRIPT_DIR}/../k8s/ingress/tls}"
readonly DEFAULT_TLS_DIR="${SCRIPT_DIR}/../k8s/ingress/tls"
readonly MIN_VALID="${TLS_MIN_VALID_SECONDS:-86400}"
readonly HOSTS=(app.kubernetes.local api.kubernetes.local)
regenerate=false; validate_only=false
for flag in "$@"; do
  case "${flag}" in
    --regenerate) regenerate=true ;;
    --validate-only) validate_only=true ;;
    *) echo "Unknown flag ${flag}" >&2; exit 1 ;;
  esac
done

# A TLS_DIR override is for tests only: never let it write the live lab-tls Secret.
if [[ "${TLS_DIR}" != "${DEFAULT_TLS_DIR}" ]] && ! ${validate_only}; then
  echo "TLS_DIR override requires --validate-only (refusing to modify Secret lab-tls)." >&2; exit 1
fi

command -v openssl >/dev/null || { echo "Required command not found: openssl" >&2; exit 1; }

# Prints a reason and returns 1 when the certificate/key pair is unusable.
validate() {
  local crt="${TLS_DIR}/tls.crt" key="${TLS_DIR}/tls.key" host
  [[ -f "${crt}" && -f "${key}" ]] || { echo "certificate or key file missing"; return 1; }
  openssl x509 -in "${crt}" -noout 2>/dev/null || { echo "tls.crt is not a valid certificate"; return 1; }
  openssl pkey -in "${key}" -noout 2>/dev/null || { echo "tls.key is not a valid private key"; return 1; }
  openssl x509 -in "${crt}" -noout -checkend 0 >/dev/null || { echo "certificate has expired"; return 1; }
  openssl x509 -in "${crt}" -noout -checkend "${MIN_VALID}" >/dev/null \
    || { echo "certificate expires within ${MIN_VALID}s"; return 1; }
  [[ "$(openssl x509 -in "${crt}" -noout -pubkey | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256)" \
    == "$(openssl pkey -in "${key}" -pubout -outform DER 2>/dev/null | openssl dgst -sha256)" ]] \
    || { echo "private key does not match the certificate"; return 1; }
  for host in "${HOSTS[@]}"; do
    openssl x509 -in "${crt}" -noout -ext subjectAltName 2>/dev/null | grep -q "DNS:${host}" \
      || { echo "certificate does not cover ${host}"; return 1; }
  done
}

generate() {
  umask 077
  mkdir -p "${TLS_DIR}"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 \
    -keyout "${TLS_DIR}/tls.key" -out "${TLS_DIR}/tls.crt" \
    -subj "/CN=${HOSTS[0]}" \
    -addext "subjectAltName=DNS:${HOSTS[0]},DNS:${HOSTS[1]}" 2>/dev/null
  echo "Generated self-signed certificate (valid 30 days)."
}

if [[ ! -f "${TLS_DIR}/tls.crt" && ! -f "${TLS_DIR}/tls.key" ]]; then
  ${validate_only} && { echo "No certificate present." >&2; exit 1; }
  generate
elif ! reason="$(validate)"; then
  if ${regenerate} && ! ${validate_only}; then
    backup="${TLS_DIR}/backup-$(date +%Y%m%d%H%M%S)"
    umask 077; mkdir -p "${backup}"
    mv "${TLS_DIR}"/tls.crt "${TLS_DIR}"/tls.key "${backup}/" 2>/dev/null || true
    echo "Invalid TLS material (${reason}); moved to ${backup}."
    generate
  else
    echo "Refusing to use TLS material: ${reason}." >&2
    echo "Fix the files in ${TLS_DIR} or rerun with --regenerate (old files are backed up)." >&2
    exit 1
  fi
fi
reason="$(validate)" || { echo "Generated TLS material invalid: ${reason}" >&2; exit 1; }
${validate_only} && { echo "TLS material valid."; exit 0; }

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" create secret tls lab-tls \
  --cert "${TLS_DIR}/tls.crt" --key "${TLS_DIR}/tls.key" \
  --dry-run=client -o yaml | kubectl --context "${CONTEXT}" apply -f - >/dev/null
echo "TLS Secret lab-tls applied."
