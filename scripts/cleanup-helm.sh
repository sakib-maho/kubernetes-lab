#!/usr/bin/env bash
# Removes ONLY the disposable Helm test release and namespace (helm-test).
# Refuses to touch a namespace that lacks the lab's helm-test label, and never
# touches kubernetes-lab. Deleting the namespace also deletes the test PVC.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="${HELM_TEST_NAMESPACE:-helm-test}"
readonly RELEASE="lab"
[[ "${NAMESPACE}" != "kubernetes-lab" ]] || { echo "Refusing to clean kubernetes-lab." >&2; exit 1; }
if ! kubectl --context "${CONTEXT}" get namespace "${NAMESPACE}" >/dev/null 2>&1; then
  echo "Namespace ${NAMESPACE} not present; nothing to clean."; exit 0
fi
label="$(kubectl --context "${CONTEXT}" get namespace "${NAMESPACE}" -o jsonpath='{.metadata.labels.kubernetes-lab/helm-test}')"
[[ "${label}" == "true" ]] || { echo "Namespace ${NAMESPACE} is not labelled kubernetes-lab/helm-test=true; refusing." >&2; exit 1; }
helm --kube-context "${CONTEXT}" -n "${NAMESPACE}" uninstall "${RELEASE}" --wait --timeout 120s 2>/dev/null || true
kubectl --context "${CONTEXT}" delete namespace "${NAMESPACE}" --wait --timeout=180s
echo "Helm test release, namespace and test PVC removed."
