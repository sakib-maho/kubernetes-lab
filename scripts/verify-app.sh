#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly CHECK_POD="app-connectivity-check"

cleanup() {
  if ! kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
    delete pod "${CHECK_POD}" --ignore-not-found --wait=true; then
    echo "Warning: could not remove verification pod ${CHECK_POD}." >&2
  fi
}
trap cleanup EXIT
cleanup

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status statefulset/postgres --timeout=240s
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status deployment/redis --timeout=180s
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status deployment/api --timeout=180s

pvc_phase="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get pvc postgres-data-postgres-0 -o jsonpath='{.status.phase}')"
if [[ "${pvc_phase}" != "Bound" ]]; then
  echo "Expected PostgreSQL PVC to be Bound, found ${pvc_phase}." >&2
  exit 1
fi

for service_name in postgres redis api; do
  endpoint_count="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
    get endpointslices -l "kubernetes.io/service-name=${service_name}" \
    -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' \
    | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "${endpoint_count}" == "0" ]]; then
    echo "Service ${service_name} has no ready endpoints." >&2
    exit 1
  fi
done

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" run "${CHECK_POD}" \
  --image busybox:1.36.1 --restart Never --command -- sleep 300
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" wait \
  --for=condition=Ready "pod/${CHECK_POD}" --timeout=120s

echo "Application Service DNS and endpoints:"
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" exec "${CHECK_POD}" -- \
  sh -c "nslookup api.${NAMESPACE}.svc.cluster.local && wget -qO- http://api:8000/health/ready && echo && wget -qO- http://api:8000/api/database && echo && wget -qO- http://api:8000/api/visits"

echo "Application verification passed."
