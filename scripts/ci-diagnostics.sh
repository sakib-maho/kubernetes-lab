#!/usr/bin/env bash
# Collects cluster diagnostics into $1 (default diagnostics/) with credentials redacted.
# Secret objects are never dumped; every Secret value found in the lab namespaces is
# additionally scrubbed from the collected text, plus URL passwords and password= pairs.
set -uo pipefail

readonly OUT="${1:-diagnostics}"
readonly CONTEXT="kind-kubernetes-lab"
mkdir -p "${OUT}"
k() { kubectl --context "${CONTEXT}" "$@"; }
run() { # <file> <command...>
  local f="${OUT}/$1"; shift
  { echo "\$ $*"; timeout 60 "$@" 2>&1; } > "${f}" || true
}

run nodes.txt kubectl --context "${CONTEXT}" get nodes -o wide
run pods-all.txt kubectl --context "${CONTEXT}" get pods -A -o wide
run events.txt kubectl --context "${CONTEXT}" get events -A --sort-by=.lastTimestamp
run workloads.txt kubectl --context "${CONTEXT}" get deploy,sts,rs,hpa,svc,endpointslices,ingress,networkpolicy,pvc -A
run top.txt kubectl --context "${CONTEXT}" top pods -A
run helm-list.txt helm --kube-context "${CONTEXT}" list -A
for ns in kubernetes-lab helm-test traefik kube-system; do
  k get ns "${ns}" >/dev/null 2>&1 || continue
  run "describe-pods-${ns}.txt" kubectl --context "${CONTEXT}" -n "${ns}" describe pods
  for pod in $(k -n "${ns}" get pods -o name 2>/dev/null | grep -E "api|postgres|redis|traefik|metrics-server|traffic|test" || true); do
    run "logs-${ns}-${pod#pod/}.txt" kubectl --context "${CONTEXT}" -n "${ns}" logs "${pod}" --all-containers --tail=300
  done
done
if k get ns helm-test >/dev/null 2>&1; then
  for rel in $(helm --kube-context "${CONTEXT}" -n helm-test list -q 2>/dev/null); do
    run "helm-history-${rel}.txt" helm --kube-context "${CONTEXT}" -n helm-test history "${rel}"
  done
fi

# Redaction: build the list of secret values to scrub (kept in memory, never written).
python3 - "${OUT}" "${CONTEXT}" <<'PY'
import base64, json, pathlib, re, subprocess, sys
out, ctx = pathlib.Path(sys.argv[1]), sys.argv[2]
values = set()
for ns in ("kubernetes-lab", "helm-test"):
    r = subprocess.run(["kubectl", "--context", ctx, "-n", ns, "get", "secrets", "-o", "json"],
                       capture_output=True, text=True)
    if r.returncode:
        continue
    for item in json.loads(r.stdout).get("items", []):
        if item.get("type", "").startswith("helm.sh/"):
            continue
        for v in (item.get("data") or {}).values():
            try:
                s = base64.b64decode(v).decode()
            except Exception:
                continue
            if len(s) >= 8 and "\n" not in s:
                values.add(s)
values = sorted(values, key=len, reverse=True)
for f in out.glob("*.txt"):
    t = f.read_text(errors="replace")
    for v in values:
        t = t.replace(v, "[REDACTED]")
    t = re.sub(r"(://[^:/\s]+:)[^@\s]+@", r"\1[REDACTED]@", t)
    t = re.sub(r"(?i)(password|passwd|secret|token)([\"']?\s*[=:]\s*)[^\s,\"']+", r"\1\2[REDACTED]", t)
    f.write_text(t)
print(f"redacted {len(values)} secret value(s) from {len(list(out.glob('*.txt')))} file(s)")
PY
