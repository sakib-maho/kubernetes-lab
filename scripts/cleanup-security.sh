#!/usr/bin/env bash
# Removes Phase 7 objects. Default: demo namespace only.
# --policies removes the data-tier NetworkPolicies; --ingress removes Traefik, the Ingress and lab-tls.
set -euo pipefail
readonly CONTEXT="kind-kubernetes-lab"
readonly NAMESPACE="kubernetes-lab"
kubectl --context "${CONTEXT}" delete namespace security-demo --ignore-not-found --wait=true
kubectl --context "${CONTEXT}" -n "${NAMESPACE}" delete pod netpol-probe --ignore-not-found
for flag in "$@"; do
  case "${flag}" in
    --policies) kubectl --context "${CONTEXT}" -n "${NAMESPACE}" delete networkpolicy/postgres-allow-api-only networkpolicy/redis-allow-api-only --ignore-not-found ;;
    --ingress)
      kubectl --context "${CONTEXT}" -n "${NAMESPACE}" delete ingress/lab-app secret/lab-tls --ignore-not-found
      kubectl --context "${CONTEXT}" delete namespace traefik --ignore-not-found --wait=true
      kubectl --context "${CONTEXT}" delete clusterrole/traefik-ingress-controller clusterrolebinding/traefik-ingress-controller ingressclass/traefik --ignore-not-found
      kubectl --context "${CONTEXT}" -n "${NAMESPACE}" delete role/traefik-ingress-controller rolebinding/traefik-ingress-controller --ignore-not-found ;;
    *) echo "Unknown flag ${flag}" >&2; exit 1 ;;
  esac
done
echo "Phase 7 cleanup done; application, PostgreSQL PVC and local credentials preserved."
