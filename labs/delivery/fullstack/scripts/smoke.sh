#!/usr/bin/env bash
# 通过入口做一轮冒烟：正常下单、库存不足、参数校验、限流、可选灰度。
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="${SHOP_HOST:-shop.home.arpa}"
BASE="http://${HOST}"
PASS=0
FAIL=0

check() {
  local name="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then
    printf '\033[1;32m[ok]\033[0m %-28s %s\n' "$name" "$got"; PASS=$((PASS+1))
  else
    printf '\033[1;31m[bad]\033[0m %-28s want %s got %s\n' "$name" "$want" "$got"; FAIL=$((FAIL+1))
  fi
}

echo "== 入口 $BASE"
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/healthz")
check "web 健康检查" 200 "$code"

echo "== 正常下单"
code=$(curl -s -o /tmp/smoke-ok.json -w '%{http_code}' -X POST "$BASE/api/orders" \
  -H 'Content-Type: application/json' -d '{"sku":"SKU-001","qty":1,"amount":299.00}')
check "POST /api/orders" 201 "$code"
jq -e '.status == "CONFIRMED" and .paymentTxId != null' /tmp/smoke-ok.json >/dev/null \
  && echo "   订单已确认，支付流水 $(jq -r .paymentTxId /tmp/smoke-ok.json)"

echo "== 幂等重放（同一个 Idempotency-Key）"
KEY="smoke-$(date +%s)"
for i in 1 2; do
  code=$(curl -s -o "/tmp/smoke-idem-${i}.json" -w '%{http_code}' -X POST "$BASE/api/orders" \
    -H 'Content-Type: application/json' -H "Idempotency-Key: ${KEY}" \
    -d '{"sku":"SKU-002","qty":1,"amount":1999.00}')
  check "POST idempotent ${i}" 201 "$code"
done
ID1=$(jq -r .id /tmp/smoke-idem-1.json)
ID2=$(jq -r .id /tmp/smoke-idem-2.json)
[[ "$ID1" == "$ID2" ]] && echo "[ok] 同一个 key 返回同一订单 ${ID1}" || {
  echo "[bad] key 相同但订单不同: ${ID1} != ${ID2}"; FAIL=$((FAIL+1))
}
TX1=$(jq -r .paymentTxId /tmp/smoke-idem-1.json)
TX2=$(jq -r .paymentTxId /tmp/smoke-idem-2.json)
[[ "$TX1" == "$TX2" ]] && echo "[ok] 未重复扣款，流水 ${TX1}" || {
  echo "[bad] 重复扣款: ${TX1} != ${TX2}"; FAIL=$((FAIL+1))
}

echo "== 库存不足"
code=$(curl -s -o /tmp/smoke-409.json -w '%{http_code}' -X POST "$BASE/api/orders" \
  -H 'Content-Type: application/json' -d '{"sku":"SKU-003","qty":5,"amount":9999.00}')
check "POST 超量" 409 "$code"
jq -e '.remaining != null' /tmp/smoke-409.json >/dev/null && echo "   剩余库存 $(jq -r .remaining /tmp/smoke-409.json)"

echo "== 参数校验"
code=$(curl -s -o /tmp/smoke-422.json -w '%{http_code}' -X POST "$BASE/api/orders" \
  -H 'Content-Type: application/json' -d '{"sku":"bad","qty":0,"amount":-1}')
check "非法 SKU" 422 "$code"

echo "== 限流（Ingress 配置 50 rps，突发 2 倍）"
seq 1 200 | xargs -P 40 -I{} curl -s -o /dev/null -w '%{http_code}\n' "$BASE/api/orders?limit=1" \
  | sort | uniq -c | tee /tmp/smoke-codes.txt
if grep -q '429' /tmp/smoke-codes.txt; then
  echo "[ok] 触发了 429"
else
  echo "[warn] 没有触发 429；检查 higress.io/route-limit-rps 是否生效"
fi

echo "== 灰度（需要 argo-rollouts 插件）"
if command -v kubectl-argo-rollouts >/dev/null; then
  kubectl argo rollouts -n shop get rollout order-service || true
else
  echo "[skip] 安装插件后可执行：kubectl argo rollouts -n shop get rollout order-service"
fi

echo
echo "通过 $PASS 项，失败 $FAIL 项"
[[ $FAIL -eq 0 ]]
