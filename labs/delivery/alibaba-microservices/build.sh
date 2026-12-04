#!/usr/bin/env bash
# 本地构建全部镜像（不拉取任何业务镜像）
set -euo pipefail
cd "$(dirname "$0")"
TAG=${TAG:-1.0.0}

docker build -f nacos/Dockerfile -t k8s-handbook/nacos:2.4.3 nacos

for service in product-service cart-service checkout-service frontend; do
  echo "==> building ${service}"
  docker build -f services/Dockerfile \
    --build-arg SERVICE="${service}" \
    -t "k8s-handbook/${service}:${TAG}" services
done

echo "镜像列表："
docker images --format 'table {{.Repository}}\t{{.Tag}}\t{{.Size}}' | grep -E 'k8s-handbook|REPOSITORY'
