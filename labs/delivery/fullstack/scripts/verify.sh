#!/usr/bin/env bash
# 验收：既有离线静态检查，也有集群检查。
#   ./scripts/verify.sh           # 离线
#   ./scripts/verify.sh --cluster # 集群 + 端到端
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER="false"
[[ "${1:-}" == "--cluster" ]] && CLUSTER="true"
fail=0
ok() { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }
bad() { printf '\033[1;31m[bad]\033[0m %s\n' "$*"; fail=1; }

echo "== YAML 语法"
while IFS= read -r f; do
  yq e '.' "$f" >/dev/null 2>&1 || bad "YAML: $f"
done < <(find . -name '*.yaml' -o -name '*.yml')
[[ $fail -eq 0 ]] && ok "全部 YAML 可解析"

echo "== Kustomize 渲染"
for d in gitops/shop-deploy/apps/shop/base gitops/shop-deploy/apps/shop/overlays/dev \
         gitops/shop-deploy/apps/shop/overlays/staging gitops/shop-deploy/apps/shop/overlays/prod \
         ci/tekton observability/grafana platform/gitlab; do
  if kubectl kustomize "$d" >/dev/null 2>&1; then ok "kustomize $d"; else bad "kustomize $d"; fi
done

echo "== Go 测试"
export GOPATH=/tmp/shop-verify-gopath GOMODCACHE=/tmp/shop-verify-gopath/pkg/mod \
       GOCACHE=/tmp/shop-verify-gocache GOSUMDB=off GOFLAGS=-mod=mod
for d in services/payment-service services/web observability/alertmanager/feishu-bridge; do
  if (cd "$d" && go test ./... >/dev/null); then ok "go test $d"; else bad "go test $d"; fi
done

echo "== Rust 测试"
if command -v cargo >/dev/null; then
  if (cd services/inventory-service && CARGO_HOME=/tmp/shop-verify-cargo \
      CARGO_TARGET_DIR=/tmp/shop-verify-target cargo test --locked >/dev/null); then
    ok "cargo test inventory-service"
  else
    bad "cargo test inventory-service"
  fi
else
  echo "[skip] 未安装 cargo"
fi

echo "== Java 测试"
if [[ "${SKIP_JAVA:-false}" == "true" ]]; then
  echo "[skip] SKIP_JAVA=true（Java 由独立 job 验证）"
elif command -v mvn >/dev/null; then
  if (cd services/order-service && mvn -B -q test >/dev/null); then ok "mvn test order-service"; else bad "mvn test"; fi
else
  echo "[skip] 未安装 mvn；可用 Docker：docker run --rm -v \$PWD:/src -w /src maven:3.9-eclipse-temurin-21 mvn -B verify"
fi

if [[ "$CLUSTER" == "true" ]]; then
  echo "== 集群"
  for r in "shop deploy/web" "shop deploy/payment-service" "shop deploy/inventory-service" "nacos statefulset/nacos"; do
    set -- $r
    if kubectl -n "$1" rollout status "$2" --timeout=120s >/dev/null 2>&1; then ok "$1/$2"; else bad "$1/$2"; fi
  done

  echo "== 端到端"
  HOST="${SHOP_HOST:-shop.home.arpa}"
  BASE="https://${HOST}"
  KEY="verify-$(date +%s)"
  code=$(curl -ks -o /tmp/shop-verify.json -w '%{http_code}' -X POST "${BASE}/api/orders" \
    -H 'Content-Type: application/json' -H "Idempotency-Key: ${KEY}" \
    -d '{"sku":"SKU-001","qty":1,"amount":299.00}')
  if [[ "$code" == "201" ]]; then ok "下单成功"; else bad "下单返回 $code: $(cat /tmp/shop-verify.json)"; fi
  ID1=$(jq -r '.id // empty' /tmp/shop-verify.json)

  code=$(curl -ks -o /tmp/shop-verify-idem.json -w '%{http_code}' -X POST "${BASE}/api/orders" \
    -H 'Content-Type: application/json' -H "Idempotency-Key: ${KEY}" \
    -d '{"sku":"SKU-001","qty":1,"amount":299.00}')
  ID2=$(jq -r '.id // empty' /tmp/shop-verify-idem.json)
  if [[ "$code" == "201" && -n "$ID1" && "$ID1" == "$ID2" ]]; then
    ok "幂等重放返回同一订单"
  else
    bad "幂等失败：${ID1} != ${ID2} (HTTP $code)"
  fi

  code=$(curl -ks -o /tmp/shop-verify.json -w '%{http_code}' -X POST "${BASE}/api/orders" \
    -H 'Content-Type: application/json' -d '{"sku":"SKU-003","qty":999,"amount":1}')
  if [[ "$code" == "409" ]]; then ok "库存不足返回 409"; else bad "库存不足返回 $code"; fi
fi

if [[ $fail -eq 0 ]]; then echo; echo "验收通过"; else echo; echo "验收失败"; exit 1; fi
