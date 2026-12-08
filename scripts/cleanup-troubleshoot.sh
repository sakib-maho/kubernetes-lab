#!/usr/bin/env bash
# Removes ONLY the disposable troubleshoot-lab namespace after ownership validation.
# Restores only nodes recorded as modified by troubleshoot.sh. Never touches kubernetes-lab.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NS="${TROUBLESHOOT_NAMESPACE:-troubleshoot-lab}"
[[ "${NS}" != "kubernetes-lab" ]] || { echo "Refusing to clean kubernetes-lab." >&2; exit 1; }
if ! kubectl --context "${CONTEXT}" get namespace "${NS}" >/dev/null 2>&1; then echo "Namespace ${NS} not present."; exit 0; fi
[[ "$(kubectl --context "${CONTEXT}" get namespace "${NS}" -o jsonpath='{.metadata.labels.kubernetes-lab/troubleshoot}')" == true ]] \
  || { echo "Namespace ${NS} lacks label kubernetes-lab/troubleshoot=true; refusing." >&2; exit 1; }
stopped="$(kubectl --context "${CONTEXT}" -n "${NS}" get configmap troubleshoot-state --ignore-not-found -o jsonpath='{.data.stopped}')"
cordoned="$(kubectl --context "${CONTEXT}" -n "${NS}" get configmap troubleshoot-state --ignore-not-found -o jsonpath='{.data.cordoned}')"
restoration_status=0
if [[ -n "${stopped}" ]]; then
  if docker start "${stopped}" >/dev/null; then echo "Restarted recorded node ${stopped}"; else echo "FAIL: could not restart recorded node ${stopped}" >&2; restoration_status=1; fi
fi
if [[ -n "${cordoned}" ]]; then
  if kubectl --context "${CONTEXT}" uncordon "${cordoned}" >/dev/null; then echo "Uncordoned recorded node ${cordoned}"; else echo "FAIL: could not uncordon recorded node ${cordoned}" >&2; restoration_status=1; fi
fi
if (( restoration_status != 0 )); then
  echo "Refusing to delete ${NS}; recorded node restoration failed." >&2
  exit "${restoration_status}"
fi
kubectl --context "${CONTEXT}" delete namespace "${NS}" --wait --timeout=180s
echo "Namespace ${NS} and its disposable PVCs removed."
