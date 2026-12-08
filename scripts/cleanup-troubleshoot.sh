#!/usr/bin/env bash
# Removes ONLY the disposable troubleshoot-lab namespace (label-checked) and makes sure
# no worker is left cordoned or stopped. Never touches kubernetes-lab.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NS="${TROUBLESHOOT_NAMESPACE:-troubleshoot-lab}"
[[ "${NS}" != "kubernetes-lab" ]] || { echo "Refusing to clean kubernetes-lab." >&2; exit 1; }
for node in $(kubectl --context "${CONTEXT}" get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}'); do
  if [[ "$(docker inspect -f '{{.State.Running}}' "${node}" 2>/dev/null)" == false ]]; then docker start "${node}" >/dev/null; echo "Restarted ${node}"; fi
  if [[ "$(kubectl --context "${CONTEXT}" get node "${node}" -o jsonpath='{.spec.unschedulable}')" == true ]]; then
    kubectl --context "${CONTEXT}" uncordon "${node}" >/dev/null; echo "Uncordoned ${node}"
  fi
done
if ! kubectl --context "${CONTEXT}" get namespace "${NS}" >/dev/null 2>&1; then echo "Namespace ${NS} not present."; exit 0; fi
[[ "$(kubectl --context "${CONTEXT}" get namespace "${NS}" -o jsonpath='{.metadata.labels.kubernetes-lab/troubleshoot}')" == true ]] \
  || { echo "Namespace ${NS} lacks label kubernetes-lab/troubleshoot=true; refusing." >&2; exit 1; }
kubectl --context "${CONTEXT}" delete namespace "${NS}" --wait --timeout=180s
echo "Namespace ${NS} and its disposable PVCs removed."
