#!/usr/bin/env bash
# 本地 kind 演示：构建四个镜像 → 建集群 → 加载镜像 → 起 MySQL/Redis/Nacos/应用。
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER="${CLUSTER:-shop-local}"
ROOT="$(pwd)"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
need() { command -v "$1" >/dev/null || { echo "缺少 $1"; exit 1; }; }

build() {
  need docker
  log "构建镜像"
  docker build -t shop-local/order-service:dev services/order-service
  docker build -t shop-local/payment-service:dev services/payment-service
  docker build -t shop-local/inventory-service:dev services/inventory-service
  docker build -t shop-local/web:dev services/web
}

up() {
  need kind
  need kubectl
  if ! kind get clusters | grep -qx "$CLUSTER"; then
    log "创建 kind 集群 $CLUSTER"
    kind create cluster --name "$CLUSTER" --wait 120s
  fi
  # 某些沙箱/CI 环境无法写 ~/.kube/config，kind 创建后没有当前 context。
  if ! kubectl config current-context >/dev/null 2>&1; then
    export KUBECONFIG="${TMPDIR:-/tmp}/shop-local-kubeconfig"
    kind export kubeconfig --name "$CLUSTER" --kubeconfig "$KUBECONFIG"
  fi
  kubectl wait --for=condition=Ready node --all --timeout=180s
  build
  log "加载镜像到 kind"
  kind load docker-image --name "$CLUSTER" \
    shop-local/order-service:dev \
    shop-local/payment-service:dev \
    shop-local/inventory-service:dev \
    shop-local/web:dev
  log "部署本地栈"
  kubectl apply -f local/stack.yaml
  kubectl -n shop-local rollout status deploy/mysql --timeout=5m
  kubectl -n shop-local rollout status deploy/nacos --timeout=5m
  kubectl -n shop-local rollout status deploy/redis --timeout=3m
  kubectl -n shop-local rollout status deploy/kafka --timeout=5m
  kubectl -n shop-local rollout status deploy/payment-service --timeout=3m
  kubectl -n shop-local rollout status deploy/inventory-service --timeout=3m
  kubectl -n shop-local rollout status deploy/order-service --timeout=5m
  kubectl -n shop-local rollout status deploy/web --timeout=3m
  log "等待 Nacos 配置发布"
  kubectl -n shop-local wait --for=condition=complete job/nacos-config --timeout=3m
  log "完成。端口转发：kubectl -n shop-local port-forward svc/web 18080:8080"
  log "然后打开 http://localhost:18080"
}

down() {
  need kind
  kind delete cluster --name "$CLUSTER"
}

test_stack() {
  need kubectl
  kubectl -n shop-local port-forward svc/web 18080:8080 >/tmp/shop-portforward.log 2>&1 &
  local pf=$!
  trap 'kill "${pf:-}" 2>/dev/null || true' EXIT
  for _ in $(seq 1 30); do
    curl -fsS localhost:18080/healthz >/dev/null 2>&1 && break
    sleep 1
  done

  echo "-- 首页"
  html=$(curl -fsS --max-time 5 localhost:18080/ || true)
  echo "$html" | grep -q 'home.shop' || { echo "首页没有渲染 home.shop"; exit 1; }

  echo "-- 正常下单"
  curl -fsS -X POST localhost:18080/api/orders \
    -H 'Content-Type: application/json' \
    -d '{"sku":"SKU-001","qty":1,"amount":299.00}' | tee /tmp/order-ok.json
  echo

  echo "-- 幂等重放"
  key="local-$(date +%s)"
  for i in 1 2; do
    curl -fsS -X POST localhost:18080/api/orders \
      -H 'Content-Type: application/json' -H "Idempotency-Key: ${key}" \
      -d '{"sku":"SKU-002","qty":1,"amount":1999.00}' > "/tmp/local-idem-${i}.json"
  done
  id1=$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' /tmp/local-idem-1.json)
  id2=$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' /tmp/local-idem-2.json)
  [ "$id1" = "$id2" ] || { echo "idempotency failed: $id1 != $id2"; exit 1; }
  echo "idempotent order: $id1"

  echo "-- 库存不足（SKU-003 初始库存 20，每单 5 件，第 5 单应失败）"
  for i in 1 2 3 4; do
    code=$(curl -s -o /tmp/order-stock-${i}.json -w '%{http_code}' -X POST localhost:18080/api/orders \
      -H 'Content-Type: application/json' \
      -d '{"sku":"SKU-003","qty":5,"amount":100.00}')
    [ "$code" = "201" ] || { echo "第 ${i} 单应成功，实际 ${code}: $(cat /tmp/order-stock-${i}.json)"; exit 1; }
  done
  code=$(curl -s -o /tmp/order-conflict.json -w '%{http_code}' -X POST localhost:18080/api/orders \
    -H 'Content-Type: application/json' \
    -d '{"sku":"SKU-003","qty":5,"amount":100.00}')
  cat /tmp/order-conflict.json; echo
  [ "$code" = "409" ] || { echo "expected 409, got $code"; exit 1; }

  echo "-- 参数校验"
  code=$(curl -s -o /tmp/order-bad.json -w '%{http_code}' -X POST localhost:18080/api/orders \
    -H 'Content-Type: application/json' -d '{"sku":"bad","qty":1,"amount":1}')
  cat /tmp/order-bad.json; echo
  [ "$code" = "422" ] || { echo "expected 422, got $code"; exit 1; }

  echo "-- outbox -> Kafka"
  id=$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' /tmp/order-ok.json)
  [ -n "$id" ] || { echo "正常下单没有返回 id"; exit 1; }
  total=0
  pending=1
  for _ in $(seq 1 30); do
    total=$(kubectl -n shop-local exec deploy/mysql -- sh -c \
      'mysql -h 127.0.0.1 -N -B -ushop -p"$MYSQL_PASSWORD" shop -e "SELECT COUNT(*) FROM outbox_events"' \
      2>/dev/null | tail -1 || true)
    pending=$(kubectl -n shop-local exec deploy/mysql -- sh -c \
      'mysql -h 127.0.0.1 -N -B -ushop -p"$MYSQL_PASSWORD" shop -e "SELECT COUNT(*) FROM outbox_events WHERE published_at IS NULL"' \
      2>/dev/null | tail -1 || true)
    [ "${total:-0}" -ge 1 ] && [ "${pending:-1}" -eq 0 ] && break
    sleep 2
  done
  if [ "${total:-0}" -lt 1 ] || [ "${pending:-1}" -ne 0 ]; then
    echo "outbox 未全部发布（total=${total:-0}, pending=${pending:-1}），当前行："
    kubectl -n shop-local exec deploy/mysql -- sh -c \
      'mysql -h 127.0.0.1 -t -ushop -p"$MYSQL_PASSWORD" shop -e "SELECT id,attempts,published_at,next_attempt_at,last_error,NOW(6) AS db_now FROM outbox_events ORDER BY created_at DESC LIMIT 8"' \
      || true
    exit 1
  fi
  echo "outbox 全部已发布：total=${total}"

  msg=$(timeout 30 kubectl -n shop-local exec deploy/kafka -- \
    /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9094 \
    --topic order-events --from-beginning --timeout-ms 12000 2>/dev/null || true)
  echo "$msg" | grep -q "$id" || { echo "Kafka 没有收到订单 $id 的事件"; echo "$msg" | tail -5; exit 1; }
  echo "kafka 收到订单 $id 的事件"

  echo "本地冒烟通过（含 outbox -> Kafka）"
}

case "${1:-up}" in
  up) up ;;
  down) down ;;
  test) test_stack ;;
  build) build ;;
  *) echo "用法: $0 up|down|test|build"; exit 2 ;;
esac
