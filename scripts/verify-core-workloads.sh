#!/usr/bin/env bash
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly CHECK_POD="core-service-check"

cleanup() {
  if ! kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
    delete pod "${CHECK_POD}" --ignore-not-found --wait=true; then
    echo "Warning: could not remove verification pod ${CHECK_POD}." >&2
  fi
}
trap cleanup EXIT

cleanup

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  rollout status deployment/core-web --timeout=180s

ready_replicas="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get deployment core-web -o jsonpath='{.status.readyReplicas}')"
if [[ "${ready_replicas}" != "2" ]]; then
  echo "Expected 2 ready replicas, found ${ready_replicas:-0}." >&2
  exit 1
fi

scheduled_nodes="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get pods -l app.kubernetes.io/name=core-web --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l | tr -d ' ')"
if [[ "${scheduled_nodes}" != "2" ]]; then
  echo "Expected replicas on 2 distinct nodes, found ${scheduled_nodes}." >&2
  exit 1
fi

pod_name="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get pods -l app.kubernetes.io/name=core-web --field-selector=status.phase=Running \
  -o jsonpath='{.items[0].metadata.name}')"

echo "ConfigMap environment value:"
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  exec "${pod_name}" -- printenv LAB_MESSAGE

echo "ConfigMap mounted file:"
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  exec "${pod_name}" -- cat /etc/lab/app.properties

endpoint_count="$(kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" \
  get endpointslices -l kubernetes.io/service-name=core-web \
  -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' \
  | sed '/^$/d' | wc -l | tr -d ' ')"
if [[ "${endpoint_count}" != "2" ]]; then
  echo "Expected 2 ready Service endpoints, found ${endpoint_count}." >&2
  exit 1
fi

kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" run "${CHECK_POD}" \
  --image busybox:1.36.1 --restart Never --command -- sleep 300
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" wait \
  --for=condition=Ready "pod/${CHECK_POD}" --timeout=120s

echo "Internal DNS and Service response:"
kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" exec "${CHECK_POD}" -- \
  sh -c "nslookup core-web.${NAMESPACE}.svc.cluster.local && wget -qO- http://core-web | grep -m1 '<title>'"

echo "Core workload verification passed."
