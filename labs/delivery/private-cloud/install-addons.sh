#!/usr/bin/env bash
# 第 3~5 层：负载均衡、入口、存储、指标。在能访问集群的工作机上，于仓库根目录执行：
#   bash labs/delivery/private-cloud/install-addons.sh
# 每一层装完都会等待就绪，失败即退出，可重复执行（helm upgrade --install 幂等）。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
METALLB_VERSION=0.16.2
TRAEFIK_VERSION=43.0.0
NFS_CSI_VERSION=4.13.6
METRICS_SERVER_VERSION=3.14.0

step() { printf '\n==> %s\n' "$*"; }

step "Helm 仓库"
helm repo add metallb https://metallb.github.io/metallb >/dev/null
helm repo add traefik https://traefik.github.io/charts >/dev/null
helm repo add csi-driver-nfs https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts >/dev/null
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >/dev/null
helm repo update >/dev/null

step "第 3 层：MetalLB ${METALLB_VERSION}"
helm upgrade --install metallb metallb/metallb --version "$METALLB_VERSION" \
  -n metallb-system --create-namespace --wait --timeout 5m
# CRD 的 webhook 就绪后才能创建地址池
kubectl -n metallb-system wait --for=condition=available deploy/metallb-controller --timeout=180s
kubectl apply -f "$ROOT/labs/network/metallb/metallb.yml"

step "第 3 层：Traefik chart ${TRAEFIK_VERSION}（入口 192.168.2.210）"
helm upgrade --install traefik traefik/traefik --version "$TRAEFIK_VERSION" \
  -n traefik-system --create-namespace -f "$ROOT/labs/network/traefik/values.yaml" \
  --wait --timeout 5m
kubectl -n traefik-system get svc traefik

step "第 4 层：csi-driver-nfs ${NFS_CSI_VERSION} + StorageClass nfs-csi"
helm upgrade --install csi-driver-nfs csi-driver-nfs/csi-driver-nfs --version "$NFS_CSI_VERSION" \
  -n kube-system --wait --timeout 5m
kubectl apply -f "$ROOT/labs/delivery/private-cloud/nfs-csi-storageclass.yaml"

step "第 5 层：metrics-server chart ${METRICS_SERVER_VERSION}"
# kubeadm 默认 kubelet 证书是自签的，不加 --kubelet-insecure-tls 会报 x509 错误
helm upgrade --install metrics-server metrics-server/metrics-server --version "$METRICS_SERVER_VERSION" \
  -n kube-system --set 'args={--kubelet-insecure-tls}' --wait --timeout 5m

step "完成"
kubectl get storageclass
kubectl get ingressclass
