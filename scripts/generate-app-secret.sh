#!/usr/bin/env bash
set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SECRET_FILE="${REPOSITORY_ROOT}/k8s/app/secret.env"
readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly POSTGRES_PVC="postgres-data-postgres-0"

if [[ -f "${SECRET_FILE}" ]]; then
  echo "Local Secret input already exists; leaving it unchanged."
  exit 0
fi

for command_name in kubectl openssl; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command not found: ${command_name}" >&2
    exit 1
  fi
done

namespace_name="$(kubectl --context "${CONTEXT}" get namespace "${NAMESPACE}" \
  --ignore-not-found -o name)"
if [[ -n "${namespace_name}" ]]; then
  pvc_name="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
    get pvc "${POSTGRES_PVC}" --ignore-not-found -o name)"
  if [[ -n "${pvc_name}" ]]; then
    cat >&2 <<'RECOVERY'
Refusing to generate new database credentials because the PostgreSQL PVC exists.
Restore the original ignored k8s/app/secret.env containing the credentials used
to initialize PostgreSQL. If the data is intentionally disposable, explicitly
delete the PostgreSQL PVC first, then rerun this script.
RECOVERY
    exit 1
  fi
fi

umask 077
postgres_password="$(openssl rand -hex 24)"

printf '%s\n' \
  'POSTGRES_DB=lab' \
  'POSTGRES_USER=lab' \
  "POSTGRES_PASSWORD=${postgres_password}" \
  "DATABASE_URL=postgresql://lab:${postgres_password}@postgres:5432/lab" \
  > "${SECRET_FILE}"

echo "Generated ignored local Secret input with restricted permissions."
