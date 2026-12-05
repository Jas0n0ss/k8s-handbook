#!/usr/bin/env bash
# ./cleanup.sh          删除实验命名空间，保留集群和控制器
# ./cleanup.sh --all    直接删除整个 kind 集群
set -euo pipefail
if [ "${1:-}" = "--all" ]; then
  kind delete cluster --name ai-lab
  exit 0
fi
kubectl delete namespace dra-lab team-a ai-infer --ignore-not-found
kubectl delete clusterqueue gpu-cq --ignore-not-found
kubectl delete resourceflavor mock-gpu --ignore-not-found
