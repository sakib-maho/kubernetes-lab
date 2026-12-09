#!/usr/bin/env bash
# Phase 11 troubleshooting exercises in the disposable namespace troubleshoot-lab.
# Each exercise: reproduce -> inspect symptoms -> identify root cause -> fix -> verify.
#
# Usage: troubleshoot.sh [--allow-node-stop] [exercise...]
#   exercises: crashloop pending selector dns missing-refs pvc drain pdb node-failure
#   default: all except node-failure (it stops a worker container; needs --allow-node-stop)
#
# Safety: the original application (namespace kubernetes-lab) is only read. Cordon/drain
# target a worker that does NOT host PostgreSQL (its PVC is node-bound), and drain uses
# --pod-selector so only disposable pods are evicted. A trap uncordons / restarts the node.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly NS="${TROUBLESHOOT_NAMESPACE:-troubleshoot-lab}"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ "${NS}" != "kubernetes-lab" ]] || { echo "FAIL: refusing to use kubernetes-lab" >&2; exit 1; }

t() { kubectl --context "${CONTEXT}" -n "${NS}" "$@"; }
orig() { kubectl --context "${CONTEXT}" -n kubernetes-lab "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
step() { echo "-- $* --"; }
ok() { echo "ok: $*"; }

allow_node_stop=false; exercises=()
for a in "$@"; do
  case "$a" in
    --allow-node-stop) allow_node_stop=true ;;
    -*) fail "unknown flag $a" ;;
    *) exercises+=("$a") ;;
  esac
done
if ((${#exercises[@]} == 0)); then
  exercises=(crashloop pending selector dns missing-refs pvc drain pdb)
  ${allow_node_stop} && exercises+=(node-failure)
fi

# val_is "<command>" <expected>: re-evaluates the command on every poll.
val_is() { [[ "$(eval "$1" 2>/dev/null)" == "$2" ]]; }
val_has() { [[ "$(eval "$1" 2>/dev/null)" == *"$2"* ]]; }
wait_for() { # <timeout> <description> <command...>
  # Bounded by poll count, not wall clock, so a host clock jump cannot cut a wait short.
  local timeout="$1" description="$2" tries=0 max=$(($1 / 2)); shift 2
  until "$@"; do ((++tries <= max)) || fail "timed out (~${timeout}s): ${description}"; sleep 2; done
  ok "${description}"
}

IMG=""; TARGET=""; STOPPED=""; CORDONED=""; SAMPLER=""; PDB_LOG=""
record_node_state() {
  t patch configmap troubleshoot-state --type=merge \
    -p "{\"data\":{\"$1\":\"$2\"}}" >/dev/null
}
stop_sampler() {
  if [[ -n "${SAMPLER}" ]]; then
    kill "${SAMPLER}" 2>/dev/null || true
    wait "${SAMPLER}" 2>/dev/null || true
    SAMPLER=""
  fi
}
cleanup() {
  local original_status=$? restoration_status=0
  trap - EXIT
  set +e
  stop_sampler
  if [[ -n "${STOPPED}" ]]; then
    echo "Restoring stopped node ${STOPPED}"
    if docker start "${STOPPED}" >/dev/null; then
      record_node_state stopped "" || { echo "FAIL: restored ${STOPPED} but could not clear recorded state" >&2; restoration_status=1; }
    else
      echo "FAIL: could not restart node ${STOPPED}" >&2; restoration_status=1
    fi
  fi
  if [[ -n "${CORDONED}" ]]; then
    echo "Restoring cordoned node ${CORDONED}"
    if kubectl --context "${CONTEXT}" uncordon "${CORDONED}" >/dev/null; then
      record_node_state cordoned "" || { echo "FAIL: uncordoned ${CORDONED} but could not clear recorded state" >&2; restoration_status=1; }
    else
      echo "FAIL: could not uncordon node ${CORDONED}" >&2; restoration_status=1
    fi
  fi
  [[ -z "${PDB_LOG}" ]] || rm -f "${PDB_LOG}"
  if (( original_status != 0 )); then exit "${original_status}"; fi
  exit "${restoration_status}"
}
trap cleanup EXIT

# ---- preflight ---------------------------------------------------------------
IMG="$(orig get deployment api -o jsonpath='{.spec.template.spec.containers[0].image}')"
[[ -n "${IMG}" ]] || fail "original API Deployment not found; run ./scripts/deploy-app.sh"
pg_node="$(orig get pod postgres-0 -o jsonpath='{.spec.nodeName}')"
TARGET="$(kubectl --context "${CONTEXT}" get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -vx "${pg_node}" | head -1)"
[[ -n "${TARGET}" ]] || fail "no worker without PostgreSQL available for cordon/drain exercises"
echo "PostgreSQL runs on ${pg_node} (never cordoned, drained or stopped); disruption target: ${TARGET}"
pvc_uid="$(orig get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')"
secret_rv="$(orig get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')"
api_gen="$(orig get deployment api -o jsonpath='{.metadata.generation}')"
pg_uid="$(orig get pod postgres-0 -o jsonpath='{.metadata.uid}')"

if kubectl --context "${CONTEXT}" get ns "${NS}" >/dev/null 2>&1; then
  [[ "$(kubectl --context "${CONTEXT}" get ns "${NS}" -o jsonpath='{.metadata.labels.kubernetes-lab/troubleshoot}')" == true ]] \
    || fail "namespace ${NS} exists without label kubernetes-lab/troubleshoot=true"
  "${SCRIPT_DIR}/cleanup-troubleshoot.sh" >/dev/null
fi
kubectl --context "${CONTEXT}" create namespace "${NS}" >/dev/null
kubectl --context "${CONTEXT}" label namespace "${NS}" kubernetes-lab/troubleshoot=true >/dev/null
t create configmap troubleshoot-state --from-literal=stopped= --from-literal=cordoned= >/dev/null

# Pod template boilerplate shared by exercises: label for selector-limited drains.
client_pod() {
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: client, labels: {exercise: troubleshoot, app: client}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - {name: c, image: "${IMG}", imagePullPolicy: IfNotPresent, command: [sleep, "3600"]}
YAML
  t wait --for=condition=Ready pod/client --timeout=90s >/dev/null
}
http_get() { t exec client -- python -c "import urllib.request as u,sys; print(u.urlopen(sys.argv[1], timeout=3).status)" "$1"; }

# ---- 1. CrashLoopBackOff -------------------------------------------------------
ex_crashloop() {
  echo "== 1. CrashLoopBackOff =="
  t apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: crash}
spec:
  replicas: 1
  selector: {matchLabels: {app: crash}}
  template:
    metadata: {labels: {app: crash, exercise: troubleshoot}}
    spec:
      containers:
        - name: c
          image: "${IMG}"
          imagePullPolicy: IfNotPresent
          command: [sh, -c, "echo 'fatal: DB_HOST is not set' >&2; exit 3"]
YAML
  step "symptoms"
  # The waiting reason CrashLoopBackOff is only visible between restarts; the kubelet's
  # BackOff event is the reliable signal (observed here: STATUS often shows "Error").
  wait_for 180 "kubelet reports Back-off restarting failed container" val_has "t get events --field-selector reason=BackOff -o jsonpath='{.items[*].message}'" "Back-off restarting failed container"
  t get pods -l app=crash
  restarted_twice() { (($(t get pod -l app=crash -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}') >= 2)); }
  wait_for 120 "restartCount >= 2" restarted_twice
  step "root cause: previous container logs and exit code"
  # Logs of an instantly-exiting container are not always retrievable (seen on CI runners:
  # "unable to retrieve container logs"), so they are shown when available and the exit
  # code plus the pod spec are the authoritative evidence.
  logs="$(t logs -l app=crash --previous --tail=3 2>/dev/null || t logs -l app=crash --tail=3 2>/dev/null || true)"
  if [[ -n "${logs}" ]]; then echo "${logs}" | sed 's/^/  log: /'; else echo "  (container logs not retrievable right now; using exit code and spec)"; fi
  t get deployment crash -o jsonpath='{.spec.template.spec.containers[0].command}{"\n"}' | grep -q "DB_HOST is not set" || fail "spec does not show the failing command"
  [[ "$(t get pod -l app=crash -o jsonpath='{.items[0].status.containerStatuses[0].lastState.terminated.exitCode}')" == 3 ]] || fail "exit code not 3"
  ok "root cause: process exits 3 because DB_HOST is not set (not an image or scheduling problem)"
  step "fix: give the container a long-running command"
  t patch deployment crash --type=json -p '[{"op":"replace","path":"/spec/template/spec/containers/0/command","value":["sh","-c","sleep 3600"]}]' >/dev/null
  t rollout status deployment/crash --timeout=120s >/dev/null
  wait_for 60 "pod Running without new restarts" val_is "t get pod -l app=crash --field-selector=status.phase=Running -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}'" 0
}

# ---- 2. Pending: insufficient resources ------------------------------------------
ex_pending() {
  echo "== 2. Pending Pod: insufficient resources =="
  t apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: hog}
spec:
  replicas: 1
  selector: {matchLabels: {app: hog}}
  template:
    metadata: {labels: {app: hog, exercise: troubleshoot}}
    spec:
      containers:
        - name: c
          image: "${IMG}"
          imagePullPolicy: IfNotPresent
          command: [sleep, "3600"]
          resources: {requests: {cpu: "1000", memory: 1Ti}}
YAML
  step "symptoms"
  wait_for 60 "pod is Pending and Unschedulable" val_is "t get pod -l app=hog -o jsonpath='{.items[0].status.conditions[?(@.type==\"PodScheduled\")].reason}'" Unschedulable
  t get pods -l app=hog
  step "root cause: scheduler event"
  wait_for 30 "event says Insufficient cpu" val_has "t get events --field-selector reason=FailedScheduling -o jsonpath='{.items[*].message}'" "Insufficient cpu"
  t get events --field-selector reason=FailedScheduling -o jsonpath='{.items[-1:].message}{"\n"}'
  ok "root cause: requests (1000 CPU, 1Ti) exceed every node's allocatable (kubectl describe node shows Allocatable)"
  step "fix: request what the workload needs"
  t patch deployment hog --type=json -p '[{"op":"replace","path":"/spec/template/spec/containers/0/resources/requests","value":{"cpu":"10m","memory":"16Mi"}}]' >/dev/null
  t rollout status deployment/hog --timeout=120s >/dev/null
  ok "pod scheduled and running"
}

# ---- 3. Service selector and targetPort -----------------------------------------
ex_selector() {
  echo "== 3. Service selector and targetPort =="
  client_pod
  t apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 1
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web, exercise: troubleshoot}}
    spec:
      containers:
        - name: c
          image: "${IMG}"
          imagePullPolicy: IfNotPresent
          command: [python, -m, http.server, "8080"]
          ports: [{containerPort: 8080}]
          readinessProbe: {tcpSocket: {port: 8080}, periodSeconds: 2}
---
apiVersion: v1
kind: Service
metadata: {name: web}
spec:
  selector: {app: wb}
  ports: [{port: 80, targetPort: 8080}]
YAML
  t rollout status deployment/web --timeout=120s >/dev/null
  endpoints() { t get endpointslices -l kubernetes.io/service-name=web -o jsonpath='{.items[*].endpoints[*].addresses[0]}'; }
  step "symptom A: Service has no endpoints"
  [[ -z "$(endpoints)" ]] || fail "expected no endpoints"
  http_get http://web:80 >/dev/null 2>&1 && fail "request unexpectedly succeeded"
  t get svc web -o wide | tail -1
  ok "request fails; EndpointSlice empty"
  step "root cause A: selector app=wb matches no Pod labels"
  [[ -z "$(t get pods -l app=wb -o name)" && -n "$(t get pods -l app=web -o name)" ]] || fail "unexpected label state"
  ok "pods carry app=web; Service selects app=wb (typo)"
  t patch svc web --type=json -p '[{"op":"replace","path":"/spec/selector/app","value":"web"}]' >/dev/null
  endpoints_present() { [[ -n "$(endpoints)" ]]; }
  wait_for 30 "endpoints appear after selector fix" endpoints_present
  step "symptom B: targetPort wrong (endpoint exists, connection refused)"
  t patch svc web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":9090}]' >/dev/null
  sleep 3
  out="$(http_get http://web:80 2>&1 || true)"
  [[ "${out}" == *"refused"* || "${out}" == *"Connection"* ]] || fail "expected connection error, got: ${out: -200}"
  ok "endpoints present but request fails: $(echo "${out}" | grep -m1 -iE 'refused|Connection' | cut -c1-120)"
  step "root cause B: Service targetPort 9090, container listens on 8080"
  t get pod -l app=web -o jsonpath='{.items[0].spec.containers[0].ports[0].containerPort}{"\n"}'
  t patch svc web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]' >/dev/null
  wait_for 30 "request succeeds after targetPort fix" val_is "http_get http://web:80" 200
}

# ---- 4. DNS -----------------------------------------------------------------------
ex_dns() {
  echo "== 4. DNS resolution failures =="
  t get svc web >/dev/null 2>&1 || ex_selector >/dev/null
  t get pod client >/dev/null 2>&1 || client_pod
  resolve() { t exec "$1" -- python -c "import socket,sys; print(socket.getaddrinfo(sys.argv[1], 80)[0][4][0])" "$2"; }
  step "baseline: CoreDNS healthy"
  [[ "$(kubectl --context "${CONTEXT}" -n kube-system get deploy coredns -o jsonpath='{.status.readyReplicas}')" -ge 1 ]] || fail "CoreDNS not ready"
  ok "short name resolves: web -> $(resolve client web)"
  step "symptom A: misspelled Service name"
  out="$(resolve client web-typo 2>&1 || true)"
  [[ "${out}" == *"Name or service not known"* || "${out}" == *"Temporary failure"* ]] || fail "expected resolution error, got ${out: -150}"
  ok "resolution fails: $(echo "${out}" | grep -m1 -E "gaierror|not known|Temporary" | cut -c1-100)"
  step "root cause A: no such Service"
  t get svc web-typo 2>&1 | tail -1 || true
  ok "fix: use the real name -> $(resolve client web.${NS}.svc.cluster.local)"
  step "symptom B: Pod with a broken resolver (dnsPolicy None, unreachable nameserver)"
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: bad-dns, labels: {exercise: troubleshoot}}
spec:
  terminationGracePeriodSeconds: 1
  dnsPolicy: None
  dnsConfig: {nameservers: ["203.0.113.1"], options: [{name: timeout, value: "1"}, {name: attempts, value: "1"}]}
  containers:
    - {name: c, image: "${IMG}", imagePullPolicy: IfNotPresent, command: [sleep, "3600"]}
YAML
  t wait --for=condition=Ready pod/bad-dns --timeout=90s >/dev/null
  out="$(resolve bad-dns web 2>&1 || true)"
  [[ "${out}" == *"Temporary failure"* || "${out}" == *"not known"* ]] || fail "expected failure, got ${out: -150}"
  ok "bad-dns cannot resolve a working Service name"
  step "root cause B: /etc/resolv.conf"
  t exec bad-dns -- cat /etc/resolv.conf | sed 's/^/  /'
  t exec client -- cat /etc/resolv.conf | sed 's/^/  (client) /'
  step "fix: remove the dnsPolicy override (default ClusterFirst) and recreate the Pod"
  t delete pod bad-dns --wait=true >/dev/null
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: bad-dns, labels: {exercise: troubleshoot}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - {name: c, image: "${IMG}", imagePullPolicy: IfNotPresent, command: [sleep, "3600"]}
YAML
  t wait --for=condition=Ready pod/bad-dns --timeout=90s >/dev/null
  ok "resolves again: web -> $(resolve bad-dns web)"
}

# ---- 5. Missing ConfigMap / Secret references --------------------------------------
ex_missing_refs() {
  echo "== 5. Missing ConfigMap or Secret references =="
  t apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: cfg}
spec:
  replicas: 1
  selector: {matchLabels: {app: cfg}}
  template:
    metadata: {labels: {app: cfg, exercise: troubleshoot}}
    spec:
      containers:
        - name: c
          image: "${IMG}"
          imagePullPolicy: IfNotPresent
          command: [sleep, "3600"]
          env:
            - {name: MODE, valueFrom: {configMapKeyRef: {name: app-settings, key: mode}}}
            - {name: TOKEN, valueFrom: {secretKeyRef: {name: app-creds, key: token}}}
YAML
  step "symptoms"
  wait_for 90 "container stuck in CreateContainerConfigError" val_is "t get pod -l app=cfg -o jsonpath='{.items[0].status.containerStatuses[0].state.waiting.reason}'" CreateContainerConfigError
  step "root cause: pod events name the missing objects"
  t get events --field-selector reason=Failed -o jsonpath='{range .items[*]}{.message}{"\n"}{end}' | sort -u | tail -2
  wait_for 30 "event mentions configmap app-settings" val_has "t get events -o jsonpath='{.items[*].message}'" 'configmap "app-settings" not found'
  step "fix 1: create the ConfigMap (still failing on the Secret)"
  t create configmap app-settings --from-literal=mode=troubleshooting >/dev/null
  t delete pod -l app=cfg --wait=false >/dev/null   # skip kubelet retry backoff
  wait_for 90 "now fails on the Secret" val_has "t get events -o jsonpath='{.items[*].message}'" 'secret "app-creds" not found'
  step "fix 2: create the Secret (disposable random value, never printed)"
  t create secret generic app-creds --from-literal=token="$(openssl rand -hex 12)" >/dev/null
  t delete pod -l app=cfg --wait=false >/dev/null
  t rollout status deployment/cfg --timeout=120s >/dev/null
  ok "pod Running with both references resolved"
}

# ---- 6. PVC binding failure ----------------------------------------------------------
ex_pvc() {
  echo "== 6. PVC binding failure (disposable storage) =="
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: scratch}
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: no-such-class
  resources: {requests: {storage: 16Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: scratch-user, labels: {exercise: troubleshoot}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - name: c
      image: "${IMG}"
      imagePullPolicy: IfNotPresent
      command: [sh, -c, "echo disposable-data > /data/f; sleep 3600"]
      volumeMounts: [{name: d, mountPath: /data}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: scratch}}]
YAML
  step "symptoms"
  wait_for 60 "pod Pending with unbound claim" val_has "t get pod scratch-user -o jsonpath='{.status.conditions[?(@.type==\"PodScheduled\")].message}'" "unbound immediate PersistentVolumeClaims"
  [[ "$(t get pvc scratch -o jsonpath='{.status.phase}')" == Pending ]] || fail "PVC not Pending"
  t get pvc scratch
  step "root cause: PVC event"
  wait_for 30 "event says the StorageClass is missing" val_has "t get events -o jsonpath='{.items[*].message}'" 'storageclass.storage.k8s.io "no-such-class" not found'
  kubectl --context "${CONTEXT}" get storageclass -o custom-columns=NAME:.metadata.name,PROVISIONER:.provisioner,BINDING:.volumeBindingMode
  step "fix: storageClassName is immutable, so recreate the disposable PVC with an existing class"
  t delete pod scratch-user --wait=true >/dev/null
  t delete pvc scratch --wait=true >/dev/null
  sc="$(kubectl --context "${CONTEXT}" get storageclass -o jsonpath='{.items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")].metadata.name}')"
  [[ -n "${sc}" ]] || fail "no default StorageClass"
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: scratch}
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: ${sc}
  resources: {requests: {storage: 16Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: scratch-user, labels: {exercise: troubleshoot}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
    - name: c
      image: "${IMG}"
      imagePullPolicy: IfNotPresent
      command: [sh, -c, "echo disposable-data > /data/f; sleep 3600"]
      volumeMounts: [{name: d, mountPath: /data}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: scratch}}]
YAML
  t wait --for=condition=Ready pod/scratch-user --timeout=120s >/dev/null
  wait_for 30 "PVC Bound" val_is "t get pvc scratch -o jsonpath='{.status.phase}'" Bound
  [[ "$(t exec scratch-user -- cat /data/f)" == disposable-data ]] || fail "data not written"
  ok "pod Running and writing to the bound volume (original PostgreSQL PVC untouched)"
}

# helpers for node exercises
spread_deploy() { # <name> <replicas> [extra pod spec yaml, indented 6]
  t apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: {name: $1}
spec:
  replicas: $2
  selector: {matchLabels: {app: $1}}
  template:
    metadata: {labels: {app: $1, exercise: troubleshoot}}
    spec:
      terminationGracePeriodSeconds: 1
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector: {matchLabels: {app: $1}}
${3:-}
      containers:
        - name: c
          image: "${IMG}"
          imagePullPolicy: IfNotPresent
          command: [sleep, "3600"]
          readinessProbe: {exec: {command: ["true"]}, periodSeconds: 2}
YAML
  t rollout status "deployment/$1" --timeout=120s >/dev/null
}
pods_on() { t get pods -l "app=$1" --field-selector=spec.nodeName="$2",status.phase=Running -o name | grep -c . || true; }
ready_count() { t get deployment "$1" -o jsonpath='{.status.readyReplicas}'; }
node_unschedulable() { [[ "$(kubectl --context "${CONTEXT}" get node "${TARGET}" -o jsonpath='{.spec.unschedulable}')" == true ]]; }

# ---- 7. cordon / drain / uncordon -----------------------------------------------------
ex_drain() {
  echo "== 7. Worker cordon, drain and uncordon (${TARGET}) =="
  # Regression guard: this unmanaged Pod shares the broad exercise label that
  # previously made kubectl drain abort. The drain selector must exclude it.
  # The bystander is pinned to the drain target, so it is always in the drain's scope
  # of candidates (reproduces the CI failure deterministically), and it carries the
  # broad exercise label that the old selector matched.
  t apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: bystander, labels: {exercise: troubleshoot, app: bystander}}
spec:
  terminationGracePeriodSeconds: 1
  nodeSelector: {kubernetes.io/hostname: "${TARGET}"}
  containers:
    - {name: c, image: "${IMG}", imagePullPolicy: IfNotPresent, command: [sleep, "3600"]}
YAML
  t wait --for=condition=Ready pod/bystander --timeout=90s >/dev/null
  client_uid="$(t get pod bystander -o jsonpath='{.metadata.uid}')"
  spread_deploy drain-demo 4
  before="$(pods_on drain-demo "${TARGET}")"
  ((before >= 1)) || fail "no demo pod landed on ${TARGET}"
  ok "${before}/4 demo pods on ${TARGET}"
  step "cordon: no new pods, running pods stay"
  record_node_state cordoned "${TARGET}"; CORDONED="${TARGET}"
  kubectl --context "${CONTEXT}" cordon "${TARGET}" >/dev/null
  kubectl --context "${CONTEXT}" get node "${TARGET}" --no-headers | awk '{print "  " $1, $2}'
  [[ "$(pods_on drain-demo "${TARGET}")" == "${before}" ]] || fail "cordon moved pods"
  ok "node SchedulingDisabled; pods unchanged"
  step "drain (only disposable pods are selected)"
  kubectl --context "${CONTEXT}" drain "${TARGET}" --pod-selector=app=drain-demo --ignore-daemonsets --delete-emptydir-data --timeout=120s 2>&1 | tail -3
  t rollout status deployment/drain-demo --timeout=120s >/dev/null
  [[ "$(pods_on drain-demo "${TARGET}")" == 0 ]] || fail "pods remain on drained node"
  [[ "$(ready_count drain-demo)" == 4 ]] || fail "replicas not recovered"
  [[ "$(t get pod bystander -o jsonpath='{.metadata.uid}')" == "${client_uid}" && "$(t get pod bystander -o jsonpath='{.spec.nodeName}')" == "${TARGET}" ]] || fail "unrelated standalone Pod was evicted or replaced"
  ok "unmanaged bystander Pod (label exercise=troubleshoot, on the drained node) remained untouched"
  # Regression: the old broad selector must be refused for this Pod (and we do not use --force).
  broad="$(kubectl --context "${CONTEXT}" drain "${TARGET}" --pod-selector=exercise=troubleshoot --ignore-daemonsets --dry-run=server 2>&1 || true)"
  if [[ "${broad}" == *"declare no controller"* && "${broad}" == *"troubleshoot-lab/bystander"* ]]; then
    ok "regression confirmed: selector exercise=troubleshoot is refused (Pods without a controller); the narrowed selector avoids it"
  else
    fail "expected the broad selector to be refused for unmanaged Pods"
  fi
  ok "all 4 replicas rescheduled to other nodes and Ready"
  step "uncordon: node schedulable again"
  kubectl --context "${CONTEXT}" uncordon "${TARGET}" >/dev/null
  record_node_state cordoned ""; CORDONED=""
  node_unschedulable && fail "node still unschedulable"
  t scale deployment/drain-demo --replicas=8 >/dev/null
  t rollout status deployment/drain-demo --timeout=120s >/dev/null
  (($(pods_on drain-demo "${TARGET}") >= 1)) || fail "no new pod used the uncordoned node"
  ok "uncordoned node receives pods again ($(pods_on drain-demo "${TARGET}") of 8)"
}

# ---- 8. PodDisruptionBudget ---------------------------------------------------------------
ex_pdb() {
  echo "== 8. PodDisruptionBudget during voluntary disruption =="
  spread_deploy pdb-demo 3
  (($(pods_on pdb-demo "${TARGET}") >= 1)) || { t scale deployment/pdb-demo --replicas=0 >/dev/null; t scale deployment/pdb-demo --replicas=3 >/dev/null; t rollout status deployment/pdb-demo --timeout=60s >/dev/null; }
  t apply -f - >/dev/null <<YAML
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata: {name: pdb-demo}
spec:
  minAvailable: 3
  selector: {matchLabels: {app: pdb-demo}}
YAML
  wait_for 30 "PDB allows 0 disruptions" val_is "t get pdb pdb-demo -o jsonpath='{.status.disruptionsAllowed}'" 0
  t get pdb pdb-demo
  step "symptom: drain is blocked"
  record_node_state cordoned "${TARGET}"; CORDONED="${TARGET}"
  if out="$(kubectl --context "${CONTEXT}" drain "${TARGET}" --pod-selector=app=pdb-demo --ignore-daemonsets --timeout=20s 2>&1)"; then fail "drain unexpectedly succeeded"; fi
  echo "${out}" | grep -E "Cannot evict|disruption budget" | head -2 | sed 's/^/  /'
  echo "${out}" | grep -q "disruption budget" || fail "drain output did not mention the disruption budget"
  [[ "$(ready_count pdb-demo)" == 3 ]] || fail "pods were evicted despite the PDB"
  ok "eviction refused; all 3 replicas still Ready"
  step "root cause: minAvailable=3 equals replicas, so disruptionsAllowed=0"
  step "fix: allow one disruption at a time"
  t patch pdb pdb-demo --type=merge -p '{"spec":{"minAvailable":null,"maxUnavailable":1}}' >/dev/null
  wait_for 30 "PDB allows 1 disruption" val_is "t get pdb pdb-demo -o jsonpath='{.status.disruptionsAllowed}'" 1
  ( min=99; while :; do n="$(ready_count pdb-demo 2>/dev/null || echo 0)"; echo "${n:-0}" >> "${PDB_LOG}"; sleep 0.5; done ) &
  SAMPLER=$!
  kubectl --context "${CONTEXT}" drain "${TARGET}" --pod-selector=app=pdb-demo --ignore-daemonsets --timeout=120s 2>&1 | tail -2
  t rollout status deployment/pdb-demo --timeout=120s >/dev/null
  stop_sampler
  lowest="$(sort -n "${PDB_LOG}" | sed -n 1p)"
  [[ "$(pods_on pdb-demo "${TARGET}")" == 0 ]] || fail "pods remain on drained node"
  (( ${lowest:-0} >= 2 )) || fail "ready replicas dropped to ${lowest} (budget allows 1 unavailable of 3)"
  ok "drain completed; lowest sampled ready count ${lowest} of 3 (budget respected)"
  kubectl --context "${CONTEXT}" uncordon "${TARGET}" >/dev/null
  record_node_state cordoned ""; CORDONED=""
  ok "node uncordoned"
}

# ---- 9. stateless recovery after worker failure ---------------------------------------------
ex_node_failure() {
  echo "== 9. Stateless workload recovery after worker failure (${TARGET}) =="
  ${allow_node_stop} || fail "this exercise stops a worker container; pass --allow-node-stop"
  tol='      tolerations:
        - {key: node.kubernetes.io/not-ready, operator: Exists, effect: NoExecute, tolerationSeconds: 15}
        - {key: node.kubernetes.io/unreachable, operator: Exists, effect: NoExecute, tolerationSeconds: 15}'
  spread_deploy stateless 4 "${tol}"
  on_target="$(pods_on stateless "${TARGET}")"
  ((on_target >= 1)) || fail "no pod on ${TARGET}"
  ok "${on_target}/4 pods on ${TARGET}; stopping its container (PostgreSQL is on ${pg_node}, untouched)"
  record_node_state stopped "${TARGET}"; STOPPED="${TARGET}"
  docker stop "${TARGET}" >/dev/null
  node_ready() { [[ "$(kubectl --context "${CONTEXT}" get node "${TARGET}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" == True ]]; }
  node_notready() { ! node_ready; }
  wait_for 150 "node ${TARGET} reported NotReady" node_notready
  kubectl --context "${CONTEXT}" get node "${TARGET}" --no-headers | awk '{print "  " $1, $2}'
  healthy_elsewhere() { [[ "$(t get pods -l app=stateless --field-selector=status.phase=Running -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==true)]}{.spec.nodeName}{"\n"}{end}' | grep -vc "^${TARGET}$" || true)" -ge 4 ]]; }
  wait_for 180 "4 Ready replicas running on surviving nodes" healthy_elsewhere
  ok "Deployment recreated the lost replicas without intervention"
  step "recovery: restart the node"
  docker start "${TARGET}" >/dev/null
  record_node_state stopped ""; STOPPED=""
  wait_for 180 "node ${TARGET} Ready again" node_ready
  wait_for 120 "no leftover Terminating pods" val_is "t get pods -l app=stateless --no-headers | grep -c Terminating || true" 0
  t rollout status deployment/stateless --timeout=120s >/dev/null
  ok "workload healthy: $(ready_count stateless)/4 Ready"
  step "original application recovered too"
  orig rollout status deployment/api --timeout=240s >/dev/null
  orig rollout status deployment/redis --timeout=240s >/dev/null
  orig wait --for=condition=Ready pod/postgres-0 --timeout=120s >/dev/null
  kubectl --context "${CONTEXT}" -n traefik rollout status deployment/traefik --timeout=240s >/dev/null
  ok "api, redis, postgres-0 and traefik Ready"
}

PDB_LOG="$(mktemp)"
for e in "${exercises[@]}"; do
  case "$e" in
    crashloop) ex_crashloop ;; pending) ex_pending ;; selector) ex_selector ;; dns) ex_dns ;;
    missing-refs) ex_missing_refs ;; pvc) ex_pvc ;; drain) ex_drain ;; pdb) ex_pdb ;; node-failure) ex_node_failure ;;
    *) fail "unknown exercise $e" ;;
  esac
done
rm -f "${PDB_LOG}"
PDB_LOG=""

echo "== original application untouched =="
[[ "$(orig get pvc postgres-data-postgres-0 -o jsonpath='{.metadata.uid}')" == "${pvc_uid}" ]] || fail "PostgreSQL PVC changed"
[[ "$(orig get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')" == "${secret_rv}" ]] || fail "app-secrets changed"
[[ "$(orig get deployment api -o jsonpath='{.metadata.generation}')" == "${api_gen}" ]] || fail "API Deployment changed"
[[ "$(orig get pod postgres-0 -o jsonpath='{.metadata.uid}')" == "${pg_uid}" ]] || fail "postgres-0 was recreated"
ok "PVC UID, app-secrets, API Deployment and the postgres-0 Pod unchanged"
echo "Troubleshooting exercises passed (${exercises[*]}). Run ./scripts/cleanup-troubleshoot.sh to remove ${NS}."
