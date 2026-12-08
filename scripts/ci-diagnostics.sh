#!/usr/bin/env bash
# Collects cluster diagnostics, redacts them, and only then writes them to $1
# (default diagnostics/) - the only directory a workflow may upload.
# Raw output goes to a private temp dir that is always deleted. Secret objects are never
# dumped; every Secret value in the lab namespaces is scrubbed from the text, plus URL
# passwords and password= pairs, and the result is re-scanned for leftovers.
# Fails safe: if Secrets cannot be listed, redaction fails, or a leftover is found,
# $1 is emptied and the script exits non-zero (the workflow then uploads nothing).
set -uo pipefail

readonly OUT="${1:-diagnostics}"
RAW="$(mktemp -d)"; readonly RAW
trap 'rm -rf "${RAW}"' EXIT
readonly CONTEXT="kind-kubernetes-lab"
mkdir -p "${RAW}"
k() { kubectl --context "${CONTEXT}" "$@"; }
run() { # <file> <command...>
  local f="${RAW}/$1"; shift
  { echo "\$ $*"; timeout 60 "$@" 2>&1; } > "${f}" || true
}

run nodes.txt kubectl --context "${CONTEXT}" get nodes -o wide
run pods-all.txt kubectl --context "${CONTEXT}" get pods -A -o wide
run events.txt kubectl --context "${CONTEXT}" get events -A --sort-by=.lastTimestamp
run workloads.txt kubectl --context "${CONTEXT}" get deploy,sts,rs,hpa,svc,endpointslices,ingress,networkpolicy,pvc -A
run top.txt kubectl --context "${CONTEXT}" top pods -A
run helm-list.txt helm --kube-context "${CONTEXT}" list -A
for ns in kubernetes-lab helm-test troubleshoot-lab traefik kube-system; do
  k get ns "${ns}" >/dev/null 2>&1 || continue
  run "describe-pods-${ns}.txt" kubectl --context "${CONTEXT}" -n "${ns}" describe pods
  for pod in $(k -n "${ns}" get pods -o name 2>/dev/null | grep -E "api|postgres|redis|traefik|metrics-server|traffic|test|canary|crash|web|cfg|stateless|pdb|drain|scratch" || true); do
    run "logs-${ns}-${pod#pod/}.txt" kubectl --context "${CONTEXT}" -n "${ns}" logs "${pod}" --all-containers --tail=300
  done
done
if k get ns helm-test >/dev/null 2>&1; then
  for rel in $(helm --kube-context "${CONTEXT}" -n helm-test list -q 2>/dev/null); do
    run "helm-history-${rel}.txt" helm --kube-context "${CONTEXT}" -n helm-test history "${rel}"
  done
fi

# Redaction: secret values are held in memory only, never written.
rm -rf "${OUT}"; mkdir -p "${OUT}"
if ! python3 - "${RAW}" "${OUT}" "${CONTEXT}" <<'PY'
import base64, json, pathlib, re, subprocess, sys
raw, out, ctx = (pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3])
values = set()
for ns in ("kubernetes-lab", "helm-test", "troubleshoot-lab"):
    exists = subprocess.run(["kubectl", "--context", ctx, "get", "ns", ns], capture_output=True).returncode == 0
    if not exists:
        continue
    r = subprocess.run(["kubectl", "--context", ctx, "-n", ns, "get", "secrets", "-o", "json"],
                       capture_output=True, text=True, timeout=60)
    if r.returncode:
        sys.exit(f"cannot list Secrets in existing namespace {ns}: refusing to publish unredacted output")
    for item in json.loads(r.stdout).get("items", []):
        if item.get("type", "").startswith("helm.sh/"):
            continue
        for v in (item.get("data") or {}).values():
            s = base64.b64decode(v).decode(errors="replace")
            for part in [s] + [p for p in s.splitlines() if p]:
                if len(part) >= 6:
                    values.add(part)
values = sorted(values, key=len, reverse=True)
files = sorted(raw.glob("*.txt"))
if not files:
    sys.exit("no diagnostics collected")
url = re.compile(r"(://[^:/\s]+:)[^@\s]+@")
pair = re.compile(r"(?i)(password|passwd|secret|token)([\"']?\s*[=:]\s*)[^\s,\"']+")
for f in files:
    t = f.read_text(errors="replace")
    for v in values:
        t = t.replace(v, "[REDACTED]")
    t = url.sub(r"\1[REDACTED]@", t)
    t = pair.sub(r"\1\2[REDACTED]", t)
    for v in values:  # self-check before anything is published
        if v in t:
            sys.exit(f"leftover secret value in {f.name}")
    (out / f.name).write_text(t)
print(f"redacted {len(values)} secret value(s) from {len(files)} file(s); re-scan clean")
PY
then
  echo "Diagnostics redaction FAILED; nothing will be published." >&2
  rm -rf "${OUT}"; exit 1
fi
