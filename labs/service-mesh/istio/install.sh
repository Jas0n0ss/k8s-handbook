#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

command -v kubectl >/dev/null || { echo "缺少 kubectl"; exit 1; }
command -v istioctl >/dev/null || { echo "缺少 istioctl"; exit 1; }

istioctl x precheck
istioctl install --set profile=demo -y
kubectl -n istio-system rollout status deploy/istiod --timeout=5m
kubectl -n istio-system rollout status deploy/istio-ingressgateway --timeout=5m

kubectl apply -f namespace.yaml
kubectl apply -f echo.yaml
kubectl apply -f gateway.yaml
kubectl apply -f clients.yaml
kubectl -n istio-lab rollout status deploy/echo-v1 --timeout=3m
kubectl -n istio-lab rollout status deploy/echo-v2 --timeout=3m
kubectl -n istio-lab wait --for=condition=Ready pod/curl-client pod/intruder --timeout=3m

echo "安装完成。Ingress 地址："
kubectl -n istio-system get svc istio-ingressgateway
