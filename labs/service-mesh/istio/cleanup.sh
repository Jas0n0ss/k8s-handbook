#!/usr/bin/env bash
set -euo pipefail

kubectl delete namespace istio-lab --ignore-not-found
kubectl delete pod plain --ignore-not-found
if [ "${1:-}" = "--all" ]; then
  istioctl uninstall --purge -y
  kubectl delete namespace istio-system --ignore-not-found
fi
