#!/usr/bin/env bash
# Security demonstrations in disposable namespace "security-demo".
# Usage: verify-security.sh [secrets|dns|rbac|netpol|app-policies|all]
# The demo namespace is always removed on exit. Secret values are never printed.
set -euo pipefail

readonly CONTEXT="kind-kubernetes-lab"
readonly APP_NS="kubernetes-lab"
readonly DEMO="security-demo"
readonly SECTION="${1:-all}"

kc() { kubectl --context "${CONTEXT}" "$@"; }
d() { kc --namespace "${DEMO}" "$@"; }
a() { kc --namespace "${APP_NS}" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
cleanup() {
  kc delete namespace "${DEMO}" --ignore-not-found --wait=true >/dev/null 2>&1 || echo "Warning: could not delete ${DEMO}" >&2
  a delete pod netpol-probe --ignore-not-found --wait=true >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
kc create namespace "${DEMO}" >/dev/null

sha() { shasum -a 256 | cut -c1-12; }
wait_until() { # <timeout> <description> <command...>
  local timeout="$1" description="$2" deadline=$((SECONDS + $1)); shift 2
  until "$@"; do ((SECONDS < deadline)) || fail "timed out (${timeout}s): ${description}"; sleep 2; done
  echo "ok: ${description}"
}

run_pod() { # <name> <labels> [extra kubectl run args... -- command]
  local name="$1" labels="$2"; shift 2
  d run "${name}" --image busybox:1.36.1 --restart Never --labels "${labels}" "$@" >/dev/null
  d wait --for=condition=Ready "pod/${name}" --timeout=90s >/dev/null
}

section_secrets() {
  echo "== Secret creation, consumption, rotation (disposable Secret) =="
  local before first second
  before="$(a get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')"
  first="$(head -c 24 /dev/urandom | base64)"
  d create secret generic demo-credentials --from-file=password=<(printf %s "${first}") >/dev/null
  d apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata: {name: consumer}
spec:
  restartPolicy: Never
  containers:
    - name: c
      image: busybox:1.36.1
      command: ["sleep", "600"]
      env:
        - name: PASSWORD
          valueFrom: {secretKeyRef: {name: demo-credentials, key: password}}
      volumeMounts:
        - {name: creds, mountPath: /etc/creds, readOnly: true}
  volumes:
    - name: creds
      secret: {secretName: demo-credentials, defaultMode: 0400}
YAML
  d wait --for=condition=Ready pod/consumer --timeout=90s >/dev/null
  local want env_hash file_hash
  want="$(printf %s "${first}" | sha)"
  env_hash="$(d exec consumer -- sh -c 'printf %s "$PASSWORD" | sha256sum' | cut -c1-12)"
  file_hash="$(d exec consumer -- sh -c 'sha256sum < /etc/creds/password' | cut -c1-12)"
  [[ "${env_hash}" == "${want}" && "${file_hash}" == "${want}" ]] || fail "consumed value does not match created Secret"
  echo "ok: Pod consumed Secret via env and read-only volume (hash ${want}; value not printed)"

  second="$(head -c 24 /dev/urandom | base64)"
  want="$(printf %s "${second}" | sha)"
  d create secret generic demo-credentials --from-file=password=<(printf %s "${second}") \
    --dry-run=client -o yaml | d replace -f - >/dev/null
  file_now() { [[ "$(d exec consumer -- sh -c 'sha256sum < /etc/creds/password' | cut -c1-12)" == "${want}" ]]; }
  wait_until 150 "mounted file picked up rotated Secret without restart" file_now
  env_hash="$(d exec consumer -- sh -c 'printf %s "$PASSWORD" | sha256sum' | cut -c1-12)"
  [[ "${env_hash}" != "${want}" ]] || fail "env var unexpectedly changed without restart"
  echo "ok: env var still holds the old value until the Pod restarts"
  d delete pod consumer --wait=true >/dev/null
  d apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata: {name: consumer}
spec:
  restartPolicy: Never
  containers:
    - name: c
      image: busybox:1.36.1
      command: ["sleep", "600"]
      env:
        - name: PASSWORD
          valueFrom: {secretKeyRef: {name: demo-credentials, key: password}}
YAML
  d wait --for=condition=Ready pod/consumer --timeout=90s >/dev/null
  env_hash="$(d exec consumer -- sh -c 'printf %s "$PASSWORD" | sha256sum' | cut -c1-12)"
  [[ "${env_hash}" == "${want}" ]] || fail "restarted Pod did not receive rotated value"
  echo "ok: restarted Pod received the rotated value"
  [[ "$(a get secret app-secrets -o jsonpath='{.metadata.resourceVersion}')" == "${before}" ]] \
    || fail "application Secret app-secrets changed"
  echo "ok: application Secret app-secrets untouched"
  d delete pod consumer --wait=true >/dev/null
}

section_dns() {
  echo "== Internal DNS and Service discovery =="
  run_pod dns-check run=dns --command -- sleep 300
  d exec dns-check -- sh -c 'grep -E "^(search|nameserver|options)" /etc/resolv.conf'
  for name in "api.${APP_NS}.svc.cluster.local" "redis.${APP_NS}.svc.cluster.local" "postgres.${APP_NS}.svc.cluster.local" "postgres-0.postgres.${APP_NS}.svc.cluster.local" "kubernetes.default.svc.cluster.local"; do
    d exec dns-check -- nslookup "${name}" 2>/dev/null | awk -v n="${name}" '/^Address: / && !/#/ {print n " -> " $2; f=1} END {exit !f}' || fail "no DNS answer for ${name}"
  done
  a get svc -o 'custom-columns=SERVICE:.metadata.name,CLUSTER-IP:.spec.clusterIP,PORTS:.spec.ports[*].port'
  a get endpointslices -o 'custom-columns=SLICE:.metadata.name,SERVICE:.metadata.labels.kubernetes\.io/service-name,ENDPOINTS:.endpoints[*].addresses[0]'
  echo "ok: Services resolve to ClusterIPs; headless postgres resolves to the Pod record"
}

section_rbac() {
  echo "== Least-privilege ServiceAccount and RBAC =="
  d apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: pod-reader}
automountServiceAccountToken: false
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: pod-reader}
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: pod-reader}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: pod-reader}
subjects:
  - {kind: ServiceAccount, name: pod-reader, namespace: security-demo}
YAML
  local sa="system:serviceaccount:${DEMO}:pod-reader" result
  check() { # <expected yes|no> <args...>
    local expected="$1"; shift
    result="$(kc auth can-i "$@" --as "${sa}" 2>/dev/null || true)"
    [[ "${result}" == "${expected}" ]] || fail "can-i $* expected ${expected}, got ${result}"
    echo "ok: can-i $* -> ${result}"
  }
  check yes list pods -n "${DEMO}"
  check yes get pods -n "${DEMO}"
  check no delete pods -n "${DEMO}"
  check no create pods -n "${DEMO}"
  check no get secrets -n "${DEMO}"
  check no list pods -n "${APP_NS}"
  check no list nodes
  check no create deployments.apps -n "${DEMO}"
  echo "-- in-cluster request with the ServiceAccount token --"
  # Reuse the image already running the API (no hard-coded version).
  api_image="$(kubectl --context "${CONTEXT}" -n kubernetes-lab get deployment api -o jsonpath='{.spec.template.spec.containers[0].image}')"
  d apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: rbac-client}
spec:
  serviceAccountName: pod-reader
  automountServiceAccountToken: true
  restartPolicy: Never
  containers:
    - name: c
      image: ${api_image}
      imagePullPolicy: IfNotPresent
      command: ["sleep", "300"]
YAML
  d wait --for=condition=Ready pod/rbac-client --timeout=90s >/dev/null
  # TLS is verified against the CA certificate mounted with the ServiceAccount token.
  status() { d exec rbac-client -- python -c "
import ssl, urllib.request, urllib.error
base = '/var/run/secrets/kubernetes.io/serviceaccount/'
ctx = ssl.create_default_context(cafile=base + 'ca.crt')
req = urllib.request.Request('https://kubernetes.default.svc/api/v1/namespaces/$1',
    headers={'Authorization': 'Bearer ' + open(base + 'token').read()})
try:
    print(urllib.request.urlopen(req, context=ctx, timeout=5).status)
except urllib.error.HTTPError as e:
    print(e.code)
"; }
  [[ "$(status "${DEMO}/pods")" == "200" ]] || fail "token could not list pods"
  echo "ok: token lists pods in ${DEMO} -> 200"
  [[ "$(status "${DEMO}/secrets")" == "403" ]] || fail "token could read secrets"
  echo "ok: token reading secrets -> 403"
  [[ "$(status "${APP_NS}/pods")" == "403" ]] || fail "token could list pods in ${APP_NS}"
  echo "ok: token listing pods in ${APP_NS} -> 403"
}

section_netpol() {
  echo "== NetworkPolicy enforcement test (kindnet) =="
  run_pod np-server app=server --command -- sh -c 'mkdir -p /www && echo ok > /www/index.html && httpd -f -p 8080 -h /www'
  run_pod np-allowed role=allowed --command -- sleep 300
  run_pod np-denied role=denied --command -- sleep 300
  local ip; ip="$(d get pod np-server -o jsonpath='{.status.podIP}')"
  reach() { d exec "$1" -- wget -q -T 3 -O /dev/null "http://${ip}:8080/" >/dev/null 2>&1; }
  reach np-allowed && reach np-denied || fail "baseline connectivity failed before any policy"
  echo "ok: before policy both clients reach the server"
  d apply -f - >/dev/null <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-role-allowed}
spec:
  podSelector: {matchLabels: {app: server}}
  policyTypes: [Ingress]
  ingress:
    - from: [{podSelector: {matchLabels: {role: allowed}}}]
      ports: [{protocol: TCP, port: 8080}]
YAML
  sleep 8
  if reach np-denied; then
    echo "NOT ENFORCED: denied client still reaches the server; the CNI ignores NetworkPolicy." >&2
    exit 2
  fi
  reach np-allowed || fail "allowed client lost access"
  echo "ok: policy enforced - allowed client connects, denied client blocked"
}

section_app_policies() {
  echo "== Application data-tier NetworkPolicies =="
  [[ -n "$(a get networkpolicy redis-allow-api-only postgres-allow-api-only -o name 2>/dev/null)" ]] \
    || fail "policies not installed; run ./scripts/install-security.sh"
  a run netpol-probe --image busybox:1.36.1 --restart Never --command -- sleep 120 >/dev/null
  a wait --for=condition=Ready pod/netpol-probe --timeout=90s >/dev/null
  for target in redis:6379 postgres:5432; do
    if a exec netpol-probe -- nc -z -w 3 "${target%%:*}" "${target##*:}" >/dev/null 2>&1; then
      fail "unlabeled Pod reached ${target}"
    fi
    echo "ok: unlabeled Pod blocked from ${target}"
  done
  local api; api="$(a get pods -l app.kubernetes.io/name=api -o jsonpath='{.items[0].metadata.name}')"
  a exec "${api}" -- python -c "import socket; socket.create_connection(('redis',6379),3); socket.create_connection(('postgres',5432),3)" \
    || fail "API Pod lost access to data tier"
  echo "ok: API Pod still reaches redis and postgres"
  a delete pod netpol-probe --wait=true >/dev/null
}

case "${SECTION}" in
  secrets) section_secrets ;;
  dns) section_dns ;;
  rbac) section_rbac ;;
  netpol) section_netpol ;;
  app-policies) section_app_policies ;;
  all) section_secrets; section_dns; section_rbac; section_netpol; section_app_policies ;;
  *) fail "unknown section ${SECTION}" ;;
esac
echo "Security verification (${SECTION}) passed."
