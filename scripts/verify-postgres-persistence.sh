#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly POD="postgres-0"
readonly EXPECTED_VALUE="survived-pod-restart"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" exec "${POD}" -- \
  psql -U lab -d lab -v ON_ERROR_STOP=1 -c \
  "CREATE TABLE IF NOT EXISTS lab_persistence_check (id text PRIMARY KEY, value text NOT NULL); INSERT INTO lab_persistence_check (id, value) VALUES ('phase4', '${EXPECTED_VALUE}') ON CONFLICT (id) DO UPDATE SET value = EXCLUDED.value;"

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" delete pod "${POD}" --wait=true
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" rollout status statefulset/postgres --timeout=240s

actual_value="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" exec "${POD}" -- \
  psql -U lab -d lab -Atqc "SELECT value FROM lab_persistence_check WHERE id = 'phase4';")"
if [[ "${actual_value}" != "${EXPECTED_VALUE}" ]]; then
  echo "Persistent value mismatch after restart." >&2
  exit 1
fi

echo "PostgreSQL test row survived Pod replacement."
