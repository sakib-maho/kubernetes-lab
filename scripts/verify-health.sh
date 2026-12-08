#!/usr/bin/env bash
# Exercises startup, readiness and liveness probes. Every wait is bounded and
# the EXIT trap restores the workloads from the committed manifests.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly API_SELECTOR="app.kubernetes.io/name=api"

k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

restore_failures=()
try_restore() { # <description> <command...>
  local description="$1"
  shift
  if ! "$@" >/dev/null; then
    restore_failures+=("${description}")
    echo "RESTORE FAILED: ${description}" >&2
  fi
}

restore() {
  local original_status=$?
  trap - EXIT
  set +e
  echo "Restoring workloads from manifests..."
  try_restore "apply manifests" k apply -k "${REPOSITORY_ROOT}/k8s/app"
  try_restore "scale postgres to 1" k scale statefulset/postgres --replicas=1
  try_restore "scale redis to 1" k scale deployment/redis --replicas=1
  try_restore "postgres rollout" k rollout status statefulset/postgres --timeout=180s
  try_restore "redis rollout" k rollout status deployment/redis --timeout=120s
  try_restore "api rollout" k rollout status deployment/api --timeout=180s
  if ((${#restore_failures[@]} > 0)); then
    echo "Restoration incomplete: ${restore_failures[*]}. Re-run ./scripts/deploy-app.sh and inspect the workloads." >&2
    ((original_status != 0)) || original_status=1
  fi
  exit "${original_status}"
}
trap restore EXIT

# wait_until <timeout-seconds> <description> <command...>
wait_until() {
  local timeout="$1" description="$2" deadline
  shift 2
  deadline=$((SECONDS + timeout))
  until "$@"; do
    if ((SECONDS >= deadline)); then fail "timed out (${timeout}s): ${description}"; fi
    sleep 2
  done
  echo "ok: ${description}"
}

api_ready_pods() {
  k get pods -l "${API_SELECTOR}" --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.metadata.deletionTimestamp}{"|"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
    | grep -c '^|True$' || true
}
api_endpoints_ready() {
  k get endpointslices -l kubernetes.io/service-name=api \
    -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' \
    | sed '/^$/d' | wc -l | tr -d ' '
}
api_restarts() {
  k get pods -l "${API_SELECTOR}" \
    -o jsonpath='{range .items[*].status.containerStatuses[*]}{.restartCount}{"\n"}{end}' \
    | awk '{s+=$1} END {print s+0}'
}
all_api_ready() { [[ "$(api_ready_pods)" == "2" && "$(api_endpoints_ready)" == "2" ]]; }
no_api_ready() { [[ "$(api_ready_pods)" == "0" && "$(api_endpoints_ready)" == "0" ]]; }
# Restarts of Pods whose template hash is not in the baseline hash list.
new_pod_restarts() {
  k get pods -l "${API_SELECTOR}" \
    -o jsonpath='{range .items[*]}{.metadata.labels.pod-template-hash}{" "}{.status.containerStatuses[0].restartCount}{"\n"}{end}' \
    | awk -v base=" ${BASELINE_HASH} " 'index(base, " " $1 " ") == 0 {s+=$2} END {print s+0}'
}
new_pod_restarted() { [[ "$(new_pod_restarts)" -ge 1 ]]; }
new_pod_ever_ready() {
  k get pods -l "${API_SELECTOR}" \
    -o jsonpath='{range .items[*]}{.metadata.labels.pod-template-hash}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
    | awk -v base=" ${BASELINE_HASH} " 'index(base, " " $1 " ") == 0 && $2 == "True"' | grep -q .
}

outage() { # <kind/name> <label>
  local target="$1" label="$2" before after
  echo "== ${label} outage =="
  before="$(api_restarts)"
  k scale "${target}" --replicas=0 >/dev/null
  wait_until 90 "API Pods unready and EndpointSlice endpoints ready=false" no_api_ready
  sleep 15 # Several probe periods: containers must stay running, not restart.
  after="$(api_restarts)"
  [[ "${before}" == "${after}" ]] || fail "API restarts changed ${before} -> ${after} during ${label} outage"
  echo "ok: API restart total unchanged (${after}) while unready"
  k get pods -l "${API_SELECTOR}" \
    -o custom-columns='POD:.metadata.name,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount'
  k scale "${target}" --replicas=1 >/dev/null
  wait_until 150 "API Pods ready again after ${label} restore" all_api_ready
  after="$(api_restarts)"
  [[ "${before}" == "${after}" ]] || fail "API restarts changed ${before} -> ${after} after ${label} recovery"
}

induce_probe_failure() { # <label> <json-patch> <new-pod-outcome: ready|never-ready>
  local label="$1" patch="$2" outcome="$3"
  echo "== ${label} =="
  BASELINE_HASH="$(k get pods -l "${API_SELECTOR}" -o jsonpath='{range .items[*]}{.metadata.labels.pod-template-hash}{" "}{end}')"
  k patch deployment/api --type=json -p "${patch}" >/dev/null
  wait_until 150 "${label}: new Pod container restarted by kubelet" new_pod_restarted
  if [[ "${outcome}" == "never-ready" ]]; then
    ! new_pod_ever_ready || fail "${label}: new Pod unexpectedly became Ready"
    [[ "$(api_endpoints_ready)" -ge 2 ]] || fail "${label}: old Pods stopped serving"
    echo "ok: new Pod never Ready; old Pods kept serving ($(api_endpoints_ready) ready endpoints)"
  fi
  k get pods -l "${API_SELECTOR}" \
    -o custom-columns='POD:.metadata.name,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount'
  k get events --sort-by=.lastTimestamp | grep -E 'Unhealthy|Killing' | tail -4 || true
  k apply -k "${REPOSITORY_ROOT}/k8s/app" >/dev/null
  k rollout status deployment/api --timeout=180s
  wait_until 90 "API Pods ready after restoring manifest" all_api_ready
}

k rollout status statefulset/postgres --timeout=120s
k rollout status deployment/redis --timeout=120s
k rollout status deployment/api --timeout=120s
wait_until 60 "baseline: two ready API endpoints" all_api_ready

for workload in api redis postgres; do
  kind=deployment; [[ "${workload}" == "postgres" ]] && kind=statefulset
  probes="$(k get "${kind}/${workload}" \
    -o jsonpath='{.spec.template.spec.containers[0].startupProbe.periodSeconds}{.spec.template.spec.containers[0].readinessProbe.periodSeconds}{.spec.template.spec.containers[0].livenessProbe.periodSeconds}')"
  [[ -n "${probes}" && ${#probes} -ge 3 ]] || fail "${workload} is missing a probe"
done
echo "ok: startup, readiness and liveness probes configured on api, redis, postgres"

outage statefulset/postgres PostgreSQL
outage deployment/redis Redis

induce_probe_failure "liveness failure" '[{"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/path","value":"/health/missing"},{"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/periodSeconds","value":2},{"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/failureThreshold","value":2}]' ready

induce_probe_failure "startup probe failure" '[{"op":"replace","path":"/spec/template/spec/containers/0/startupProbe/httpGet/path","value":"/health/missing"},{"op":"replace","path":"/spec/template/spec/containers/0/startupProbe/failureThreshold","value":2}]' never-ready

echo "== Final state =="
k get pods -o wide
k get endpointslices -l kubernetes.io/service-name=api
echo "Health verification passed."
