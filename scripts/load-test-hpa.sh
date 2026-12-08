#!/usr/bin/env bash
# Generates internal HTTP load with a temporary Pod, then asserts HPA scale-up
# and scale-down. Every wait is bounded; the load Pod is always removed.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly LOAD_POD="load-generator"
readonly WORKERS="${LOAD_WORKERS:-12}"
readonly SCALE_UP_TIMEOUT=300
readonly SCALE_DOWN_TIMEOUT=420

k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
cleanup() {
  k delete pod "${LOAD_POD}" --ignore-not-found --wait=true >/dev/null 2>&1 \
    || echo "Warning: could not remove ${LOAD_POD}; run ./scripts/cleanup-resources.sh" >&2
}
trap cleanup EXIT
cleanup

cpu_utilization() {
  k get hpa api -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}'
}
hpa_replicas() { k get hpa api -o jsonpath='{.status.currentReplicas}'; }
ready_endpoints() {
  k get endpointslices -l kubernetes.io/service-name=api \
    -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' \
    | sed '/^$/d' | wc -l | tr -d ' '
}
snapshot() {
  k get hpa api --no-headers
  k get pods -l app.kubernetes.io/name=api --no-headers \
    -o 'custom-columns=POD:.metadata.name,NODE:.spec.nodeName,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount'
}

[[ "$(hpa_replicas)" == "2" ]] || fail "expected 2 replicas before the test, found $(hpa_replicas)"
k top pods -l app.kubernetes.io/name=api >/dev/null || fail "Metrics API has no API Pod metrics"

echo "Starting ${WORKERS} load workers..."
k run "${LOAD_POD}" --image busybox:1.36.1 --restart Never \
  --command -- sh -c "
    for i in \$(seq ${WORKERS}); do
      ( while :; do
          wget -q -T 2 -O /dev/null http://api:8000/health/ready || echo FAIL >> /tmp/errors
          echo OK >> /tmp/count
        done ) &
    done
    wait" >/dev/null
k wait --for=condition=Ready "pod/${LOAD_POD}" --timeout=60s >/dev/null

peak=2
deadline=$((SECONDS + SCALE_UP_TIMEOUT))
until ((peak >= 4)); do
  ((SECONDS < deadline)) || { snapshot; fail "HPA did not reach 4 replicas in ${SCALE_UP_TIMEOUT}s"; }
  sleep 10
  current="$(hpa_replicas)"; ((current > peak)) && peak=$current
  echo "t=${SECONDS}s replicas=${current} ready_endpoints=$(ready_endpoints) cpu=$(cpu_utilization)"
done
k rollout status deployment/api --timeout=120s
deadline=$((SECONDS + 90))
until [[ "$(ready_endpoints)" == "$(k get deploy api -o jsonpath='{.status.replicas}')" ]]; do
  ((SECONDS < deadline)) || fail "not all scaled replicas became ready endpoints"
  sleep 3
done
echo "ok: scaled up to ${peak} replicas, all ready"
snapshot
echo "Scheduling decisions:"
k get events --field-selector reason=Scheduled --sort-by=.lastTimestamp \
  -o 'custom-columns=MESSAGE:.message' | grep "pod/api-\|api-" | tail -4 || true
echo "HPA conditions:"
k get hpa api -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}){"\n"}{end}'
k top pods -l app.kubernetes.io/name=api

errors="$(k exec "${LOAD_POD}" -- sh -c 'if [ -f /tmp/errors ]; then wc -l < /tmp/errors; else echo 0; fi')"
total="$(k exec "${LOAD_POD}" -- sh -c 'wc -l < /tmp/count')"
echo "Requests during scale-up: total=${total} failed=${errors}"
((total > 0)) || fail "load generator sent no requests"
((errors == 0)) || fail "${errors} of ${total} requests failed during scale-up"

echo "Redeploying while scaled above the minimum..."
before_replicas="$(k get deployment api -o jsonpath='{.spec.replicas}')"
((before_replicas > 2)) || fail "expected more than 2 replicas before redeploy, found ${before_replicas}"
"$(dirname "${BASH_SOURCE[0]}")/deploy-app.sh" >/dev/null
after_replicas="$(k get deployment api -o jsonpath='{.spec.replicas}')"
((after_replicas >= before_replicas)) || fail "redeploy reset replicas ${before_replicas} -> ${after_replicas}"
echo "ok: redeploy kept HPA-managed replicas (${before_replicas} -> ${after_replicas})"

echo "Stopping load..."
cleanup
deadline=$((SECONDS + SCALE_DOWN_TIMEOUT))
until [[ "$(hpa_replicas)" == "2" ]]; do
  ((SECONDS < deadline)) || { snapshot; fail "HPA did not scale back to 2 in ${SCALE_DOWN_TIMEOUT}s"; }
  sleep 15
  current="$(hpa_replicas)"; ((current > peak)) && peak=$current
  echo "t=${SECONDS}s replicas=$(hpa_replicas) cpu=$(cpu_utilization)"
done
echo "ok: scaled down to 2 replicas"
k get events --field-selector involvedObject.name=api,involvedObject.kind=HorizontalPodAutoscaler \
  --sort-by=.lastTimestamp -o 'custom-columns=REASON:.reason,MESSAGE:.message' | tail -6
echo "HPA load test passed (peak ${peak}; failed requests ${errors} of ${total})."
