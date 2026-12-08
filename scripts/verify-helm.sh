#!/usr/bin/env bash
# Phase 9 verification of helm/kubernetes-lab in the disposable namespace helm-test
# (own Secret with random credentials, own PVC). The Kustomize-managed
# kubernetes-lab namespace is only read, to prove it is untouched.
# Requires Helm 4 and images kubernetes-lab-app:0.2.0 and :0.3.0 loaded into kind.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NS="${HELM_TEST_NAMESPACE:-helm-test}"
[[ "${NS}" != "kubernetes-lab" ]] || { echo "FAIL: refusing to use kubernetes-lab as the test namespace" >&2; exit 1; }
readonly REL="lab"
readonly FULL="lab-kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly CHART="${SCRIPT_DIR}/../helm/kubernetes-lab"
readonly WORK="$(mktemp -d)"
readonly TRAFFIC="traffic"

h() { helm --kube-context "${CONTEXT}" -n "${NS}" "$@"; }
k() { kubectl --context "${CONTEXT}" -n "${NS}" "$@"; }
orig() { kubectl --context "${CONTEXT}" -n kubernetes-lab "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
trap 'k delete pod "${TRAFFIC}" --ignore-not-found --wait=false >/dev/null 2>&1 || true; rm -rf "${WORK}"' EXIT

wait_for() { # <timeout> <description> <command...>
  local timeout="$1" description="$2" deadline=$((SECONDS + $1)); shift 2
  until "$@" >/dev/null 2>&1; do ((SECONDS < deadline)) || fail "timed out (${timeout}s): ${description}"; sleep 2; done
  echo "ok: ${description}"
}

for c in helm kubectl openssl docker; do command -v "$c" >/dev/null || fail "missing command: $c"; done
[[ "$(helm version --short)" == v4.* ]] || fail "Helm 4 required (got $(helm version --short))"
# Every eligible (non control-plane) node must hold the images, or Pods scheduled there fail to pull.
workers="$(kubectl --context "${CONTEXT}" get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}')"
[[ -n "${workers}" ]] || fail "no worker nodes found"
for node in ${workers}; do
  for v in 0.2.0 0.3.0; do
    images="$(docker exec "${node}" crictl images 2>/dev/null || true)"  # capture first: grep -q + pipefail can SIGPIPE
    grep -q "kubernetes-lab-app *${v}" <<<"${images}" \
      || fail "image ${v} not loaded on ${node}; run ./scripts/build-app-image.sh ${v}"
  done
done

echo "== 1. static validation =="
helm lint "${CHART}" --set existingSecret=x | tail -1
out="$(helm template "${REL}" "${CHART}" 2>&1 || true)"; [[ "${out}" == *"existingSecret is required"* ]] || fail "template did not demand existingSecret"
echo "ok: missing existingSecret rejected"
helm template "${REL}" "${CHART}" --set existingSecret=x --set image.pullPolicy=Sometimes >/dev/null 2>&1 && fail "schema accepted invalid pullPolicy"
helm template "${REL}" "${CHART}" --set existingSecret=x --set autoscaling.targetCPUUtilizationPercentage=500 >/dev/null 2>&1 && fail "schema accepted CPU target 500"
echo "ok: values.schema.json rejects invalid pullPolicy and CPU target"
helm template "${REL}" "${CHART}" --set existingSecret=x > "${WORK}/default.yaml"
grep -q "kind: Secret" "${WORK}/default.yaml" && fail "chart renders a Secret"
grep -A8 "kind: Deployment" "${WORK}/default.yaml" | grep -q "replicas:" && fail "HPA-managed Deployment renders replicas"
echo "ok: chart renders no Secret; Deployment omits replicas while HPA is enabled"
helm template "${REL}" "${CHART}" --set existingSecret=x --set autoscaling.enabled=false --set api.replicas=3 | grep -q "replicas: 3" || fail "api.replicas ignored when autoscaling disabled"
echo "ok: api.replicas used when autoscaling disabled"
helm package "${CHART}" -d "${WORK}" | sed 's#/.*/#package: #'
[[ -f "${WORK}/kubernetes-lab-0.1.0.tgz" ]] || fail "package missing"

echo "== 2. isolated namespace, disposable credentials =="
HELM_TEST_NAMESPACE="${NS}" "${SCRIPT_DIR}/cleanup-helm.sh" >/dev/null
pvc_uid_orig="$(orig get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')"
secret_rv_orig="$(orig get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')"
api_gen_orig="$(orig get deployment api -o jsonpath='{.metadata.generation}')"
ing_rv_orig="$(orig get ingress lab-app -o jsonpath='{.metadata.resourceVersion}')"
kubectl --context "${CONTEXT}" create namespace "${NS}" >/dev/null
kubectl --context "${CONTEXT}" label namespace "${NS}" kubernetes-lab/helm-test=true >/dev/null
pw="$(openssl rand -hex 16)"
k create secret generic lab-db \
  --from-literal=POSTGRES_DB=helmlab --from-literal=POSTGRES_USER=helmlab --from-literal=POSTGRES_PASSWORD="${pw}" \
  --from-literal=DATABASE_URL="postgresql://helmlab:${pw}@${FULL}-postgres:5432/helmlab" >/dev/null
cat > "${WORK}/values.yaml" <<YAML
existingSecret: lab-db
YAML
helm template "${REL}" "${CHART}" -f "${WORK}/values.yaml" -n "${NS}" | k apply --dry-run=server -f - >/dev/null || fail "server-side validation failed"
echo "ok: server-side dry-run of rendered manifests"
h install "${REL}" "${CHART}" -f "${WORK}/values.yaml" --dry-run=server >/dev/null || fail "helm install --dry-run=server failed"
echo "ok: helm install --dry-run=server"

echo "== 3. install (Helm 4: --rollback-on-failure implies --wait) =="
h install "${REL}" "${CHART}" -f "${WORK}/values.yaml" --rollback-on-failure --timeout 5m | sed -n '1,4p'
h status "${REL}" | grep -E "^STATUS"
all_ready() { [[ "$(k get deployment "${FULL}-api" -o jsonpath='{.status.readyReplicas}/{.status.updatedReplicas}')" == "$(k get deployment "${FULL}-api" -o jsonpath='{.spec.replicas}')/$(k get deployment "${FULL}-api" -o jsonpath='{.spec.replicas}')" ]]; }
wait_for 120 "API fully ready" all_ready
h test "${REL}" --logs --timeout 120s | grep -E "^ok|^version|Phase|Succeeded" || fail "helm test failed"
echo "ok: helm test passed (API, database, Redis reachable; PostgreSQL/Redis refuse a non-API Pod)"
k get networkpolicy -o name | sed 's/^/  /'

echo "== 4. secret handling =="
h get all "${REL}" | grep -q "${pw}" && fail "credential found in Helm release output"
h get values "${REL}" -a | grep -q "${pw}" && fail "credential found in values"
# Decode every stored release record (base64 twice, gzip); any decoding error fails the scan.
records="$(k get secrets -l owner=helm -o name)"
[[ -n "${records}" ]] || fail "no Helm release records found to scan"
for rec in ${records}; do
  decoded="$(k get "${rec}" -o jsonpath='{.data.release}' | base64 -d | base64 -d | gunzip)" || fail "could not decode ${rec}"
  [[ "${decoded}" == *'"chart"'* ]] || fail "decoded ${rec} does not look like a release record"
  [[ "${decoded}" != *"${pw}"* ]] || fail "credential found in ${rec}"
done
helm get manifest "${REL}" -n "${NS}" --kube-context "${CONTEXT}" | grep -q "kind: Secret" && fail "release manifest contains a Secret"
echo "ok: credentials absent from values, manifest and stored release record; chart references Secret lab-db by name"

echo "== 5. traffic + persistence marker =="
psql_exec() { k exec "${FULL}-postgres-0" -- sh -c "psql -qtA -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -c \"$1\""; }
psql_exec "CREATE TABLE IF NOT EXISTS helm_check (id int primary key, note text); INSERT INTO helm_check VALUES (1,'before-helm-upgrade') ON CONFLICT DO NOTHING;" >/dev/null
k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: ${TRAFFIC}}
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 1
  containers:
    - name: t
      image: kubernetes-lab-app:0.2.0
      imagePullPolicy: IfNotPresent
      command: [python, -u, -c]
      args:
        - |
          import json, time, urllib.request, urllib.error
          u = "http://${FULL}-api:8000"
          while True:
              try: code = urllib.request.urlopen(u + "/health/ready", timeout=3).status
              except urllib.error.HTTPError as e: code = e.code
              except Exception: code = 0
              try: ver = json.load(urllib.request.urlopen(u + "/api/version", timeout=3))["version"]
              except Exception: ver = "none"
              print(int(time.time()), code, ver, flush=True)
              time.sleep(0.2)
YAML
value_is() { [[ "$(eval "$1")" == "$2" ]]; }  # re-evaluates the command on every poll
wait_for 60 "traffic pod running" value_is "k get pod ${TRAFFIC} -o jsonpath='{.status.phase}'" Running
log_lines() { k logs "${TRAFFIC}" | grep -c . || true; }
window() { # <label> <start-line>  -> prints counts; sets LAST_FAILED
  local slice; slice="$(k logs "${TRAFFIC}" | tail -n +"$(($2 + 1))")"
  local total failed versions
  total="$(grep -c . <<<"${slice}" || true)"
  failed="$(awk '$2 != 200 || $3 == "none"' <<<"${slice}" | grep -c . || true)"
  versions="$(awk '$3 != "none" {print $3}' <<<"${slice}" | sort | uniq -c | awk '{printf "%s x%s ", $2, $1}')"
  echo "[$1] requests=${total} failed=${failed} versions: ${versions}"
  LAST_FAILED="${failed}"
}
live_version() { k logs "${TRAFFIC}" --tail=3 | awk 'END {print $3}'; }
wait_version() { wait_for 60 "traffic served by $1" value_is live_version "$1"; }
wait_version 0.2.0
total_failed=0
account() { total_failed=$((total_failed + LAST_FAILED)); }

echo "== 6. upgrade 0.2.0 -> 0.3.0 (helm upgrade) under traffic =="
s="$(log_lines)"
h upgrade "${REL}" "${CHART}" -f "${WORK}/values.yaml" --set image.tag=0.3.0 --rollback-on-failure --timeout 5m | sed -n '1,3p'
wait_version 0.3.0; sleep 3; window "upgrade 0.3.0" "${s}"; account
[[ "$(k get deployment "${FULL}-api" -o jsonpath='{.spec.template.spec.containers[0].image}')" == "kubernetes-lab-app:0.3.0" ]] || fail "image not 0.3.0"

echo "== 7. rollback to revision 1 =="
s="$(log_lines)"
h rollback "${REL}" 1 --wait --timeout 5m
wait_version 0.2.0; sleep 3; window "helm rollback -> 0.2.0" "${s}"; account
h history "${REL}"

echo "== 8. failed upgrade, auto recovery (--rollback-on-failure) =="
s="$(log_lines)"
if h upgrade "${REL}" "${CHART}" -f "${WORK}/values.yaml" --set image.tag=9.9.9-missing --rollback-on-failure --timeout 60s >"${WORK}/fail1.log" 2>&1; then
  fail "upgrade with missing image unexpectedly succeeded"
fi
tail -2 "${WORK}/fail1.log"
[[ "$(h status "${REL}" -o json | sed -n 's/.*"status":"\([a-z-]*\)".*/\1/p' | head -1)" == deployed ]] || fail "release not deployed after auto-rollback"
all_ready || fail "API not fully ready after auto-rollback"
[[ "$(k get deployment "${FULL}-api" -o jsonpath='{.spec.template.spec.containers[0].image}')" == "kubernetes-lab-app:0.2.0" ]] || fail "image not restored by auto-rollback"
wait_version 0.2.0; window "failed upgrade + auto-rollback" "${s}"; account
h history "${REL}" | tail -4

echo "== 9. failed upgrade, manual recovery (helm rollback) =="
s="$(log_lines)"
if h upgrade "${REL}" "${CHART}" -f "${WORK}/values.yaml" --set image.tag=9.9.9-missing --wait --timeout 60s >"${WORK}/fail2.log" 2>&1; then
  fail "upgrade with missing image unexpectedly succeeded"
fi
tail -1 "${WORK}/fail2.log"
status_now="$(h status "${REL}" | awk '/^STATUS/ {print $2}')"
[[ "${status_now}" == failed ]] || fail "expected release status failed, got ${status_now}"
echo "ok: release status is 'failed'; healthy Pods kept serving"
good="$(h history "${REL}" -o json | tr '{' '\n' | grep '"status":"superseded"' | sed -n 's/.*"revision":\([0-9]*\).*/\1/p' | tail -1)"
echo "last good revision: ${good}"
h rollback "${REL}" "${good}" --wait --timeout 5m
[[ "$(h status "${REL}" | awk '/^STATUS/ {print $2}')" == deployed ]] || fail "release not deployed after manual rollback"
wait_version 0.2.0; window "failed upgrade + manual rollback" "${s}"; account
echo "total failed sampled requests across upgrade/rollback/failure scenarios: ${total_failed}"
[[ "${total_failed}" -eq 0 ]] || fail "${total_failed} sampled request(s) failed"

echo "== 10. HPA ownership =="
hpa_name="${FULL}-api"
k scale deployment "${FULL}-api" --replicas=3 >/dev/null
h upgrade "${REL}" "${CHART}" -f "${WORK}/values.yaml" --wait --timeout 5m >/dev/null
[[ "$(k get deployment "${FULL}-api" -o jsonpath='{.spec.replicas}')" == 3 ]] || fail "helm upgrade reset the HPA-managed replica count"
echo "ok: helm upgrade left replicas at 3 (not reset to chart default); HPA scales back later per its stabilization window"
wait_for 240 "HPA returns replicas to minReplicas (2)" value_is "k get deployment ${FULL}-api -o jsonpath='{.spec.replicas}'" 2
k get hpa "${hpa_name}" --no-headers | sed 's/^/  /'

echo "== 11. PostgreSQL persistence across uninstall (PVC retained) =="
pvc="postgres-data-${FULL}-postgres-0"
pvc_uid="$(k get pvc "${pvc}" -o jsonpath='{.metadata.uid}')"
h uninstall "${REL}" --wait --timeout 120s
k get pvc "${pvc}" >/dev/null || fail "PVC removed by helm uninstall"
[[ "$(k get pvc "${pvc}" -o jsonpath='{.metadata.uid}')" == "${pvc_uid}" ]] || fail "PVC changed"
echo "ok: PVC ${pvc} survives helm uninstall"
h install "${REL}" "${CHART}" -f "${WORK}/values.yaml" --rollback-on-failure --timeout 5m >/dev/null
wait_for 120 "API ready after reinstall" all_ready
[[ "$(psql_exec "SELECT note FROM helm_check WHERE id=1")" == "before-helm-upgrade" ]] || fail "marker lost after reinstall"
[[ "$(k get pvc "${pvc}" -o jsonpath='{.metadata.uid}')" == "${pvc_uid}" ]] || fail "reinstall did not reuse the PVC"
echo "ok: marker row survived uninstall + reinstall on the same PVC"
h history "${REL}" | tail -3

echo "== 12. original application untouched =="
[[ "$(orig get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')" == "${pvc_uid_orig}" ]] || fail "original PVC changed"
[[ "$(orig get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')" == "${secret_rv_orig}" ]] || fail "original Secret changed"
[[ "$(orig get deployment api -o jsonpath='{.metadata.generation}')" == "${api_gen_orig}" ]] || fail "original API Deployment changed"
[[ "$(orig get ingress lab-app -o jsonpath='{.metadata.resourceVersion}')" == "${ing_rv_orig}" ]] || fail "original Ingress changed"
orig get deployment api -o jsonpath='{.metadata.labels}' | grep -q helm && fail "original app has Helm labels"
echo "ok: kubernetes-lab PVC, Secret, API Deployment and Ingress unchanged; no Helm ownership"
echo "Helm verification passed. Run ./scripts/cleanup-helm.sh to remove the test release and namespace."
