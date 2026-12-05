#!/usr/bin/env bash
# 发一笔带固定 traceparent 的订单，再从 Tempo 查回整条 trace。
set -euo pipefail

SHOP_URL="${SHOP_URL:-http://shop.home.arpa}"
TEMPO_PORT="${TEMPO_PORT:-13200}"
TRACE_ID="$(openssl rand -hex 16)"
SPAN_ID="$(openssl rand -hex 8)"
PARENT="00-${TRACE_ID}-${SPAN_ID}-01"

command -v jq >/dev/null || { echo "需要 jq"; exit 1; }

echo "trace_id=${TRACE_ID}"
curl -fsSL -k --post301 --post302 --post303 -X POST "${SHOP_URL}/api/orders" \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: trace-${TRACE_ID}" \
  -H "traceparent: ${PARENT}" \
  -d '{"sku":"SKU-001","qty":1,"amount":299.00}' | jq -c .

kubectl -n observability port-forward svc/tempo "${TEMPO_PORT}:3200" >/tmp/tempo-port-forward.log 2>&1 &
PF_PID=$!
trap 'kill "${PF_PID:-}" 2>/dev/null || true' EXIT
sleep 3

TRACE=""
for _ in $(seq 1 20); do
  TRACE=$(curl -fsS "http://127.0.0.1:${TEMPO_PORT}/api/traces/${TRACE_ID}" 2>/dev/null || true)
  [[ -n "$TRACE" ]] && break
  sleep 1
done

if [[ -z "$TRACE" ]]; then
  echo "Tempo 没有查到 trace ${TRACE_ID}" >&2
  echo "检查：Collector 是否收到 span、Tempo 是否在 24h 保留期内、采样是否丢弃" >&2
  exit 1
fi

echo "--- services ---"
echo "$TRACE" | jq -r '[.batches[]?.resource.attributes[]? | select(.key=="service.name") | .value.stringValue] | unique | .[]'

echo "--- spans ---"
echo "$TRACE" | jq -r '
  .batches[]? as $b
  | ($b.resource.attributes[]? | select(.key=="service.name") | .value.stringValue) as $svc
  | $b.scopeSpans[]?.spans[]?
  | "\($svc)\t\(.name)\t\(.spanId)"'

SERVICES=$(echo "$TRACE" | jq -r '[.batches[]?.resource.attributes[]? | select(.key=="service.name") | .value.stringValue] | unique | join(",")')
for want in web order-service payment-service inventory-service; do
  echo "$SERVICES" | grep -q "$want" || { echo "缺少服务 ${want} 的 span" >&2; exit 1; }
done
echo "trace 完整：${SERVICES}"
