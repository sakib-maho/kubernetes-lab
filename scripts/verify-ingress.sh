#!/usr/bin/env bash
# Verifies host/path routing and HTTPS through Traefik via a loopback-only port-forward.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly CERT="${SCRIPT_DIR}/../k8s/ingress/tls/tls.crt"
readonly HTTP_PORT=18080 HTTPS_PORT=18443
readonly APP=app.kubernetes.local API=api.kubernetes.local

fail() { echo "FAIL: $*" >&2; exit 1; }
"${SCRIPT_DIR}/generate-tls.sh" --validate-only >/dev/null || fail "TLS certificate missing or invalid; run ./scripts/generate-tls.sh"
[[ "$(kubectl --context "${CONTEXT}" -n traefik get svc traefik -o jsonpath='{.spec.type}')" == "ClusterIP" ]] \
  || fail "Traefik Service must stay ClusterIP (no external exposure)"

kubectl --context "${CONTEXT}" -n traefik port-forward --address 127.0.0.1 \
  service/traefik "${HTTP_PORT}:80" "${HTTPS_PORT}:443" >/dev/null 2>&1 &
pf=$!
trap 'kill ${pf} 2>/dev/null || true' EXIT
deadline=$((SECONDS + 30))
until curl -s -o /dev/null --max-time 2 -H "Host: ${APP}" "http://127.0.0.1:${HTTP_PORT}/"; do
  ((SECONDS < deadline)) || fail "port-forward not ready in 30s"
  sleep 1
done

http() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H "Host: $1" "http://127.0.0.1:${HTTP_PORT}$2"; }
https() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 --cacert "${CERT}" \
  --resolve "$1:${HTTPS_PORT}:127.0.0.1" "https://$1:${HTTPS_PORT}$2"; }
expect() { # <description> <expected> <actual>
  [[ "$2" == "$3" ]] || fail "$1: expected $2, got $3"
  echo "ok: $1 -> $3"
}

expect "HTTP  ${APP}/" 200 "$(http ${APP} /)"
expect "HTTP  ${APP}/health/ready" 200 "$(http ${APP} /health/ready)"
expect "HTTP  ${APP}/api/database" 200 "$(http ${APP} /api/database)"
expect "HTTP  ${API}/api/database" 200 "$(http ${API} /api/database)"
expect "HTTP  ${API}/docs" 200 "$(http ${API} /docs)"
expect "HTTP  ${API}/ (path not routed)" 404 "$(http ${API} /)"
expect "HTTP  ${API}/health/ready (path not routed)" 404 "$(http ${API} /health/ready)"
expect "HTTP  unknown host" 404 "$(http unknown.kubernetes.local /)"
expect "HTTPS ${APP}/" 200 "$(https ${APP} /)"
expect "HTTPS ${API}/api/visits" 200 "$(https ${API} /api/visits)"
body="$(curl -s --max-time 5 --cacert "${CERT}" --resolve "${APP}:${HTTPS_PORT}:127.0.0.1" "https://${APP}:${HTTPS_PORT}/")"
grep -q "<title>" <<<"${body}" || fail "frontend HTML not served over HTTPS"
echo "ok: frontend HTML served over HTTPS with verified certificate"
echo "Ingress verification passed."
