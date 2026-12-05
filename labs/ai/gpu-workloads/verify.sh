#!/usr/bin/env bash
# 逐项检查实验结果，任何一项失败立即退出。
set -euo pipefail

echo "== DRA：DeviceClass 与 ResourceSlice"
kubectl get deviceclass gpu.example.com
kubectl get resourceslice -o custom-columns=NODE:.spec.nodeName,DRIVER:.spec.driver,DEVICES:.spec.devices[*].name

if kubectl get ns dra-lab >/dev/null 2>&1; then
  echo "== DRA：每个 Pod 拿到的设备"
  for p in $(kubectl -n dra-lab get pod --field-selector=status.phase=Running -o name); do
    printf '%s  ' "$p"; kubectl -n dra-lab logs "$p" | tr '\n' ' '; echo
  done
  kubectl -n dra-lab get resourceclaim
fi

if kubectl get ns team-a >/dev/null 2>&1; then
  echo "== Kueue：Workload 准入情况"
  kubectl -n team-a get workloads.kueue.x-k8s.io
  kubectl get clusterqueue gpu-cq -o jsonpath='{range .status.flavorsUsage[*].resources[*]}{.name}={.total}{"\n"}{end}'
fi

if kubectl get ns ai-infer >/dev/null 2>&1; then
  echo "== Inference Gateway"
  kubectl -n ai-infer get inferencepool,gateway,httproute
  kubectl -n ai-infer get httproute qwen -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'; echo
fi
