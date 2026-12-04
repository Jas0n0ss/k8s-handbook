#!/usr/bin/env bash
# 构建并推送演示所需的全部镜像。CI 之外的首次部署需要它来打破「先有镜像还是先有流水线」的循环。
#   REGISTRY=harbor.home.arpa/shop TAG=bootstrap ./scripts/build-images.sh
#   PUSH=false ./scripts/build-images.sh          # 只构建，不推送
set -euo pipefail
cd "$(dirname "$0")/.."

REGISTRY="${REGISTRY:-harbor.home.arpa/shop}"
TAG="${TAG:-bootstrap}"
PUSH="${PUSH:-true}"
BRIDGE_TAG="${BRIDGE_TAG:-1.0.0}"

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
command -v docker >/dev/null || { echo "缺少 docker"; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker daemon 不可用"; exit 1; }

SERVICES=(order-service payment-service inventory-service web)
for svc in "${SERVICES[@]}"; do
  log "构建 ${REGISTRY}/${svc}:${TAG}"
  docker build -t "${REGISTRY}/${svc}:${TAG}" "services/${svc}"
done

log "构建 ${REGISTRY}/feishu-bridge:${BRIDGE_TAG}"
docker build -t "${REGISTRY}/feishu-bridge:${BRIDGE_TAG}" observability/alertmanager/feishu-bridge

if [[ "$PUSH" == "true" ]]; then
  log "推送镜像（需要先 docker login ${REGISTRY%%/*}）"
  for svc in "${SERVICES[@]}"; do
    docker push "${REGISTRY}/${svc}:${TAG}"
  done
  docker push "${REGISTRY}/feishu-bridge:${BRIDGE_TAG}"
  log "完成。部署仓库的 bootstrap tag 与 1.0.0 bridge tag 已可用"
else
  log "PUSH=false，跳过推送"
fi

docker images --format '{{.Repository}}:{{.Tag}} {{.Size}}' | grep -E "${REGISTRY}/(order|payment|inventory|web|feishu)" || true
