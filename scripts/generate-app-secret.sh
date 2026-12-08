#!/usr/bin/env bash
set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SECRET_FILE="${REPOSITORY_ROOT}/k8s/app/secret.env"

if [[ -f "${SECRET_FILE}" ]]; then
  echo "Local Secret input already exists; leaving it unchanged."
  exit 0
fi

if ! command -v openssl >/dev/null 2>&1; then
  echo "Required command not found: openssl" >&2
  exit 1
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
