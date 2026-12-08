#!/usr/bin/env bash
# Release exercises under continuous traffic through Ingress:
#   A successful rolling update   B nonexistent image tag   C invalid readiness probe
#   D rollback to previous / specific revision   E data and HPA-ownership checks
# Every wait is bounded. The EXIT trap restores the manifest version and reports
# restoration failures without hiding the original failure status.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPOSITORY_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly BASE_VERSION="${BASE_VERSION:-0.2.0}"
readonly NEW_VERSION="${NEW_VERSION:-0.3.0}"
readonly HTTP_PORT=18081
readonly WORK="$(mktemp -d)"
readonly TRAFFIC_LOG="${WORK}/traffic.log"
readonly SAMPLE_LOG="${WORK}/endpoints.log"
readonly HOST=app.kubernetes.local

k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
background=()

stop_background() {
  for pid in "${background[@]:-}"; do
    if [[ -n "${pid}" ]]; then kill "${pid}" 2>/dev/null || true; wait "${pid}" 2>/dev/null || true; fi
  done
  background=()
}
restore_failures=()
# Drops the marker table and proves it is gone; safe to call repeatedly.
drop_marker_table() {
  k exec postgres-0 -- sh -c 'psql -qtA -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "DROP TABLE IF EXISTS release_check"' >/dev/null 2>&1 || return 1
  [[ -z "$(k exec postgres-0 -- sh -c 'psql -qtA -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT to_regclass('"'"'public.release_check'"'"')"' 2>/dev/null)" ]]
}
restore() {
  local original_status=$?
  trap - EXIT
  set +e
  stop_background
  drop_marker_table || restore_failures+=("drop release_check table")
  echo "Restoring api to the manifest version..."
  k apply -k "${REPOSITORY_ROOT}/k8s/app" >/dev/null || restore_failures+=("apply manifests")
  k annotate deployment/api --overwrite "kubernetes.io/change-cause=restored manifest ${BASE_VERSION}" >/dev/null || true
  k rollout status deployment/api --timeout=180s || restore_failures+=("api rollout")
  rm -rf "${WORK}"
  if ((${#restore_failures[@]} > 0)); then
    echo "Restoration incomplete: ${restore_failures[*]}. Run ./scripts/deploy-app.sh." >&2
    ((original_status != 0)) || original_status=1
  fi
  exit "${original_status}"
}
trap restore EXIT

wait_until() { # <timeout> <description> <command...>
  local timeout="$1" description="$2" deadline=$((SECONDS + $1)); shift 2
  until "$@"; do ((SECONDS < deadline)) || fail "timed out (${timeout}s): ${description}"; sleep 2; done
  echo "ok: ${description}"
}

# wait_for_value <timeout> <description> <expected-glob> <command...> re-runs the command each poll.
wait_for_value() {
  local timeout="$1" description="$2" expected="$3" deadline=$((SECONDS + $1)); shift 3
  until [[ "$("$@" 2>/dev/null)" == ${expected} ]]; do ((SECONDS < deadline)) || fail "timed out (${timeout}s): ${description}"; sleep 2; done
  echo "ok: ${description}"
}

ready_endpoints() {
  k get endpointslices -l kubernetes.io/service-name=api \
    -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' | sed '/^$/d' | wc -l | tr -d ' '
}
deployed_image() { k get deployment api -o jsonpath='{.spec.template.spec.containers[0].image}'; }
replicas() { k get deployment api -o jsonpath='{.spec.replicas}'; }
live_version() { curl -s --max-time 3 -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/api/version" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p'; }
all_serving() { [[ "$(k get deployment api -o jsonpath='{.status.readyReplicas}/{.status.replicas}/{.status.updatedReplicas}')" == "$(replicas)/$(replicas)/$(replicas)" ]]; }

# ---- preflight --------------------------------------------------------------
kubectl --context "${CONTEXT}" -n traefik get deployment traefik >/dev/null 2>&1 \
  || fail "Ingress missing; run ./scripts/install-ingress.sh"
# Every eligible (non control-plane) node must hold the images.
for node in $(kubectl --context "${CONTEXT}" get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}'); do
  for v in "${BASE_VERSION}" "${NEW_VERSION}"; do
    images="$(docker exec "${node}" crictl images 2>/dev/null || true)"  # capture first: grep -q + pipefail can SIGPIPE
    grep -q "kubernetes-lab-app *${v}" <<<"${images}" \
      || fail "image ${v} not loaded on ${node}; run ./scripts/build-app-image.sh ${v}"
  done
done
pvc_uid_before="$(k get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')"
secret_rv_before="$(k get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')"
replicas_before="$(replicas)"
wait_until 90 "baseline ${BASE_VERSION} deployed and fully ready" all_serving
[[ "$(deployed_image)" == "kubernetes-lab-app:${BASE_VERSION}" ]] || fail "baseline image is $(deployed_image)"

# Data-integrity marker in a disposable table (dropped at the end).
psql_exec() { k exec postgres-0 -- sh -c "psql -qtA -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -c \"$1\""; }
psql_exec "CREATE TABLE IF NOT EXISTS release_check (id int primary key, note text); INSERT INTO release_check VALUES (1, 'before-release') ON CONFLICT DO NOTHING;" >/dev/null
marker() { psql_exec "SELECT note FROM release_check WHERE id=1"; }
[[ "$(marker)" == "before-release" ]] || fail "could not write data marker"

# ---- traffic through Ingress -------------------------------------------------
kubectl --context "${CONTEXT}" -n traefik port-forward --address 127.0.0.1 service/traefik "${HTTP_PORT}:80" >/dev/null 2>&1 &
background+=($!)
wait_for_value 30 "Ingress reachable" "?*" live_version

( while :; do
    out="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/health/ready" 2>/dev/null || echo 000)"
    ver="$(curl -s --max-time 3 -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/api/version" 2>/dev/null | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
    echo "$(date +%s) ${out} ${ver:-none}" >> "${TRAFFIC_LOG}"
    sleep 0.2
  done ) &
background+=($!)
( while :; do echo "$(date +%s) $(ready_endpoints)" >> "${SAMPLE_LOG}"; sleep 1; done ) &
background+=($!)

mark() { wc -l < "${TRAFFIC_LOG}" | tr -d ' '; }
# window_report <label> <start-line> : requests, failures, versions seen, min ready endpoints
window_report() {
  local label="$1" start="$2"
  local slice; slice="$(tail -n +"$((start + 1))" "${TRAFFIC_LOG}")"
  local total failed versions
  total="$(grep -c . <<<"${slice}" || true)"
  failed="$(awk '$2 != 200 || $3 == "none"' <<<"${slice}" | grep -c . || true)"
  versions="$(awk '$3 != "none" {print $3}' <<<"${slice}" | sort | uniq -c | awk '{printf "%s x%s ", $2, $1}')"
  echo "[${label}] requests=${total} failed=${failed} versions: ${versions}"
  LAST_FAILED="${failed}"
}
min_endpoints_since() { awk -v t="$1" '$1 >= t {if (m == "" || $2 < m) m = $2} END {print m + 0}' "${SAMPLE_LOG}"; }

echo "== A: successful rolling update ${BASE_VERSION} -> ${NEW_VERSION} under traffic =="
sleep 3
start="$(mark)"; t0="$(date +%s)"
k get pods -l app.kubernetes.io/name=api -w --no-headers -o 'custom-columns=T:.metadata.creationTimestamp,POD:.metadata.name,READY:.status.containerStatuses[0].ready,PHASE:.status.phase,DEL:.metadata.deletionTimestamp' > "${WORK}/transitions.log" 2>&1 &
background+=($!)
"${SCRIPT_DIR}/release.sh" "${NEW_VERSION}" | tail -2
sleep 3
window_report "update ${NEW_VERSION}" "${start}"
min_ep="$(min_endpoints_since "${t0}")"
echo "minimum ready endpoints during update: ${min_ep}"
echo "Pod transitions (watch):"; sed 's/^/  /' "${WORK}/transitions.log" | uniq | head -20
[[ "${min_ep}" -ge "${replicas_before}" ]] || fail "ready endpoints dropped to ${min_ep} (maxUnavailable 0)"
[[ "$(live_version)" == "${NEW_VERSION}" ]] || fail "live version is $(live_version)"
echo "ok: all traffic now served by ${NEW_VERSION}; ready endpoints never below ${replicas_before}"
update_failed="${LAST_FAILED}"

failed_rollout() { # <label> <expect-condition-reason>
  local label="$1" start t0 min_ep
  start="$(mark)"; t0="$(date +%s)"
  wait_for_value 150 "${label}: Progressing=False (ProgressDeadlineExceeded)" ProgressDeadlineExceeded \
    k get deployment api -o jsonpath='{.status.conditions[?(@.type=="Progressing")].reason}'
  window_report "${label}" "${start}"
  min_ep="$(min_endpoints_since "${t0}")"
  echo "minimum ready endpoints during failed rollout: ${min_ep}"
  [[ "${min_ep}" -ge "${replicas_before}" ]] || fail "${label}: healthy replicas stopped serving"
  [[ "$(live_version)" == "${NEW_VERSION}" ]] || fail "${label}: traffic no longer served by ${NEW_VERSION}"
  echo "-- rollout status / ReplicaSets / Pods / events --"
  k rollout status deployment/api --timeout=5s 2>&1 | tail -1 || true
  k get rs -l app.kubernetes.io/name=api -o 'custom-columns=RS:.metadata.name,DESIRED:.spec.replicas,READY:.status.readyReplicas,REV:.metadata.annotations.deployment\.kubernetes\.io/revision,IMAGE:.spec.template.spec.containers[0].image'
  k get pods -l app.kubernetes.io/name=api -o 'custom-columns=POD:.metadata.name,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount,WAITING:.status.containerStatuses[0].state.waiting.reason'
  k get events --sort-by=.lastTimestamp | grep -E 'Failed|BackOff|Unhealthy|ProgressDeadline' | tail -4 || true
  k get deployment api -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}){"\n"}{end}'
  FAILED_ROLLOUT_FAILURES="${LAST_FAILED}"
}

echo "== B: failed rollout - unavailable image tag =="
k set image deployment/api "api=kubernetes-lab-app:9.9.9-missing" >/dev/null
k annotate deployment/api --overwrite "kubernetes.io/change-cause=bad image tag" >/dev/null
pull_error() { k get pods -l app.kubernetes.io/name=api -o jsonpath='{.items[*].status.containerStatuses[0].state.waiting.reason}'; }
wait_for_value 60 "new Pod reports an image pull error" "*Pull*" pull_error
failed_rollout "bad image"
image_failed="${FAILED_ROLLOUT_FAILURES}"
k rollout history deployment/api | tail -6
echo "-- rollback with kubectl rollout undo --"
start="$(mark)"
"${SCRIPT_DIR}/rollback.sh" | grep -E "successfully|REVISION" | head -2
wait_until 60 "fully ready after undo" all_serving
[[ "$(deployed_image)" == "kubernetes-lab-app:${NEW_VERSION}" ]] || fail "undo did not restore ${NEW_VERSION}"
window_report "undo from bad image" "${start}"

echo "== C: failed rollout - invalid readiness probe =="
k patch deployment/api --type=json -p '[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/health/does-not-exist"}]' >/dev/null
k annotate deployment/api --overwrite "kubernetes.io/change-cause=invalid readiness probe" >/dev/null
unready_running() { k get pods -l app.kubernetes.io/name=api --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.status.containerStatuses[0].ready}{" "}{end}'; }
wait_for_value 60 "new Pod is running but not Ready" "*false*" unready_running
failed_rollout "bad readiness probe"
probe_failed="${FAILED_ROLLOUT_FAILURES}"
echo "-- rollback to a specific revision (the ${BASE_VERSION} ReplicaSet) --"
revision="$(k get rs -l app.kubernetes.io/name=api -o jsonpath="{range .items[?(@.spec.template.spec.containers[0].image=='kubernetes-lab-app:${BASE_VERSION}')]}{.metadata.annotations.deployment\.kubernetes\.io/revision}{\"\n\"}{end}" | sort -n | tail -1)"
[[ -n "${revision}" ]] || fail "no ReplicaSet revision found for ${BASE_VERSION}"
echo "target revision: ${revision}"
start="$(mark)"
"${SCRIPT_DIR}/rollback.sh" "${revision}" | grep -E "successfully" | head -1
wait_until 60 "fully ready after rollback to revision ${revision}" all_serving
wait_for_value 30 "live version is ${BASE_VERSION} again" "${BASE_VERSION}" live_version
window_report "rollback to revision ${revision}" "${start}"
k get deployment api -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.httpGet.path}{"\n"}' | grep -qx /health/ready || fail "readiness path not restored by rollback"
echo "ok: readiness probe path restored by rollback"

echo "== E: health, connectivity, data integrity and HPA ownership =="
[[ "$(marker)" == "before-release" ]] || fail "data marker changed"
echo "ok: PostgreSQL marker row intact"
[[ "$(k get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')" == "${pvc_uid_before}" ]] || fail "PVC identity changed"
[[ "$(k get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')" == "${secret_rv_before}" ]] || fail "app-secrets changed"
echo "ok: PVC identity and application Secret unchanged"
[[ "$(k get deployment api -o jsonpath='{.status.readyReplicas}')" == "$(replicas)" ]] || fail "replicas not all ready"
[[ "$(k get hpa api -o jsonpath='{.status.desiredReplicas}')" == "$(replicas)" ]] || fail "Deployment replicas differ from HPA desired"
[[ "$(replicas)" == "${replicas_before}" ]] || fail "replica count changed ${replicas_before} -> $(replicas)"
echo "ok: replicas ${replicas_before} -> $(replicas); HPA desiredReplicas matches; manifest sets no replicas"
curl -sf -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/api/database" | grep -q '"lab"' || fail "database endpoint failed"
echo "ok: PostgreSQL endpoint responds through Ingress"
before_visits="$(curl -sf -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/api/visits" | sed -n 's/.*"visits":\([0-9]*\).*/\1/p')"
after_visits="$(curl -sf -H "Host: ${HOST}" "http://127.0.0.1:${HTTP_PORT}/api/visits" | sed -n 's/.*"visits":\([0-9]*\).*/\1/p')"
[[ -n "${before_visits}" && "${after_visits}" -gt "${before_visits}" ]] || fail "Redis visit counter did not increment (${before_visits:-?} -> ${after_visits:-?})"
[[ "$(k exec deploy/redis -- redis-cli ping 2>/dev/null)" == "PONG" ]] || fail "redis-cli ping failed"
echo "ok: Redis connectivity (visit counter ${before_visits} -> ${after_visits}, PONG)"
drop_marker_table || fail "release_check table still present"
echo "ok: marker table dropped and confirmed absent"
stop_background
total_all="$(grep -c . "${TRAFFIC_LOG}")"; failed_all="$(awk '$2 != 200 || $3 == "none"' "${TRAFFIC_LOG}" | grep -c . || true)"
echo "Overall: requests=${total_all} failed=${failed_all} (update ${update_failed}, bad image ${image_failed}, bad probe ${probe_failed} failed requests)"
[[ "${failed_all}" -eq 0 ]] || { awk '$2 != 200 || $3 == "none"' "${TRAFFIC_LOG}" | head -5 >&2; fail "${failed_all} sampled request(s) failed (non-200 health or missing version)"; }
echo "Release verification passed."
