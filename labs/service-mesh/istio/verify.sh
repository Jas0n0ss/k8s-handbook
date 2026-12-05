#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

kubectl -n istio-lab get pods -o wide
istioctl proxy-status

HOST=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
PORT=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.spec.ports[?(@.name=="http2")].port}')
if [ -z "${HOST}" ]; then
  echo "Ingress 没有 ExternalIP，改用 port-forward："
  kubectl -n istio-system port-forward svc/istio-ingressgateway 8080:80
  exit 0
fi
echo "Gateway: http://${HOST}:${PORT}/"
curl -sS -H 'Host: echo.example.com' "http://${HOST}:${PORT}/" && echo
