#!/usr/bin/env bash
# Verifies resources, Metrics API, HPA and scheduling, then demonstrates CPU
# throttling and OOMKilled in a disposable namespace (always removed on exit).
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
readonly DEMO="resource-demo"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

k() { kubectl --context "${CONTEXT}" --namespace "${NAMESPACE}" "$@"; }
d() { kubectl --context "${CONTEXT}" --namespace "${DEMO}" "$@"; }
# Reuse the image already running the API instead of a hard-coded version.
API_IMAGE="$(k get deployment api -o jsonpath='{.spec.template.spec.containers[0].image}')"
fail() { echo "FAIL: $*" >&2; exit 1; }
cleanup() {
  kubectl --context "${CONTEXT}" delete namespace "${DEMO}" --ignore-not-found --wait=true >/dev/null 2>&1 \
    || echo "Warning: could not delete namespace ${DEMO}; run ./scripts/cleanup-resources.sh" >&2
}
trap cleanup EXIT
cleanup

echo "== Requests and limits =="
for target in deployment/api deployment/redis statefulset/postgres; do
  out="$(k get "${target}" -o jsonpath='{.spec.template.spec.containers[0].resources.requests.cpu}/{.spec.template.spec.containers[0].resources.requests.memory} {.spec.template.spec.containers[0].resources.limits.cpu}/{.spec.template.spec.containers[0].resources.limits.memory}')"
  [[ "${out}" =~ ^[0-9]+m/[0-9]+Mi\ [0-9a-z]+/[0-9]+Mi$ ]] || fail "${target} resources incomplete: ${out}"
  echo "ok: ${target} requests ${out% *} limits ${out#* }"
done

echo "== Metrics API =="
kubectl --context "${CONTEXT}" get apiservice v1beta1.metrics.k8s.io \
  -o jsonpath='{.status.conditions[?(@.type=="Available")].status}{"\n"}' | grep -qx True || fail "Metrics API unavailable"
kubectl --context "${CONTEXT}" top nodes
k top pods

echo "== HPA =="
[[ "$(k get hpa api -o jsonpath='{.spec.minReplicas}/{.spec.maxReplicas}/{.spec.metrics[0].resource.target.averageUtilization}')" == "2/5/50" ]] || fail "unexpected HPA spec"
# Freshly (re)created Pods have no metrics for a while; give the HPA up to 120s.
deadline=$((SECONDS + 120))
until [[ "$(k get hpa api -o jsonpath='{.status.conditions[?(@.type=="ScalingActive")].status}')" == True ]]; do
  ((SECONDS < deadline)) || { k get hpa api -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}){"\n"}{end}'; fail "HPA ScalingActive is not True"; }
  sleep 5
done
k get hpa api -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}){"\n"}{end}'
if grep -q '^  replicas:' "${SCRIPT_DIR}/../k8s/app/07-api-deployment.yaml"; then
  fail "api Deployment manifest sets replicas; deploy would reset HPA-managed scale"
fi
echo "ok: manifest leaves api replicas to the HPA"

echo "== Scheduling =="
nodes="$(k get pods -l app.kubernetes.io/name=api --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l | tr -d ' ')"
[[ "${nodes}" -ge 2 ]] || fail "API Pods are not spread across worker nodes"
k get pods -o wide
echo "ok: API Pods spread across ${nodes} nodes"

kubectl --context "${CONTEXT}" create namespace "${DEMO}" >/dev/null

echo "== CPU throttling demo (limit 100m, busy loop) =="
d apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: cpu-throttle
spec:
  restartPolicy: Never
  containers:
    - name: spin
      image: busybox:1.36.1
      command: ["sh", "-c", "while :; do :; done"]
      resources:
        requests: {cpu: 100m, memory: 16Mi}
        limits: {cpu: 100m, memory: 32Mi}
YAML
d wait --for=condition=Ready pod/cpu-throttle --timeout=90s >/dev/null
deadline=$((SECONDS + 90)); throttled=0
until ((throttled > 0)); do
  ((SECONDS < deadline)) || fail "no throttling observed"
  sleep 5
  throttled="$(d exec cpu-throttle -- sh -c 'awk "/^nr_throttled/{print \$2}" /sys/fs/cgroup/cpu.stat')"
done
d exec cpu-throttle -- sh -c 'grep -E "^(nr_periods|nr_throttled|throttled_usec)" /sys/fs/cgroup/cpu.stat'
sleep 20
d top pod cpu-throttle --no-headers || echo "(metrics not yet scraped for demo Pod)"
echo "ok: busy loop throttled (nr_throttled=${throttled}); not killed"

echo "== OOMKilled demo (limit 48Mi, allocate 200Mi) =="
d apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: oom
spec:
  restartPolicy: Never
  containers:
    - name: hog
      image: ${API_IMAGE}
      imagePullPolicy: IfNotPresent
      command: ["python", "-c", "b = bytearray(200 * 1024 * 1024); import time; time.sleep(60)"]
      resources:
        requests: {cpu: 50m, memory: 32Mi}
        limits: {cpu: 200m, memory: 48Mi}
YAML
deadline=$((SECONDS + 90)); reason=""
until [[ "${reason}" == "OOMKilled" ]]; do
  ((SECONDS < deadline)) || fail "OOMKilled not observed (last reason: ${reason:-none})"
  sleep 3
  reason="$(d get pod oom -o jsonpath='{.status.containerStatuses[0].state.terminated.reason}')"
done
d get pod oom -o jsonpath='reason={.status.containerStatuses[0].state.terminated.reason} exitCode={.status.containerStatuses[0].state.terminated.exitCode}{"\n"}'
echo "ok: container terminated with OOMKilled"

echo "== Final application state =="
k get pods,hpa
echo "Resource verification passed."
