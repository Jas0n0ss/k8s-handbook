#!/usr/bin/env bash
# 带着自己生成的 traceparent 调用 API Server，打印 trace_id，方便到 Jaeger 里精确查找。
# 用法：bash traced-request.sh [namespace]
# 依赖：kubectl 已能访问集群，本机有 curl 与 openssl
set -euo pipefail

NS=${1:-default}
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CA=$(mktemp)
trap 'rm -f "$CA"' EXIT
kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$CA"

# 用一个只读 SA 的短期 Token，不动 kubeconfig 里的管理员凭据
kubectl -n "$NS" get serviceaccount trace-demo >/dev/null 2>&1 || kubectl -n "$NS" create serviceaccount trace-demo >/dev/null
kubectl get clusterrolebinding trace-demo-view >/dev/null 2>&1 || \
  kubectl create clusterrolebinding trace-demo-view --clusterrole=view --serviceaccount="$NS:trace-demo" >/dev/null
TOKEN=$(kubectl -n "$NS" create token trace-demo --duration=10m)

TRACE_ID=$(openssl rand -hex 16)
SPAN_ID=$(openssl rand -hex 8)
TRACEPARENT="00-${TRACE_ID}-${SPAN_ID}-01"

echo "traceparent: $TRACEPARENT"
curl -sS --cacert "$CA" \
  -H "Authorization: Bearer $TOKEN" \
  -H "traceparent: $TRACEPARENT" \
  "$SERVER/api/v1/namespaces/$NS/pods?limit=5" \
  -o /dev/null -w "HTTP %{http_code}  %{time_total}s\n"
echo "到 Jaeger 搜索 trace_id：$TRACE_ID"
