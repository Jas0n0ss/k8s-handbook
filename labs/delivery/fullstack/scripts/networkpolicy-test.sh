#!/usr/bin/env bash
# NetworkPolicy 实测：kind + Calico，验证默认拒绝、跨命名空间放行、kubelet 探针。
#   ./scripts/networkpolicy-test.sh
#   KEEP=true ./scripts/networkpolicy-test.sh     # 失败后保留集群排查
#   CLUSTER=my-np ./scripts/networkpolicy-test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER="${CLUSTER:-shop-np}"
KEEP="${KEEP:-false}"
FAIL=0

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
ok() { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }
bad() { printf '\033[1;31m[bad]\033[0m %s\n' "$*"; FAIL=1; }

need() { command -v "$1" >/dev/null || { echo "缺少 $1"; exit 1; }; }
need kind
need kubectl
need curl

cleanup() {
  if [[ "$KEEP" == "true" || "$FAIL" -ne 0 ]]; then
    echo "保留集群 ${CLUSTER}；排查完执行：kind delete cluster --name ${CLUSTER}"
    return
  fi
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "创建 kind 集群（关闭默认 CNI，准备装 Calico）"
if ! kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  # 沙箱里 kind 写 ~/.kube/config 可能失败，但集群已经创建；下面单独导出 kubeconfig。
  kind create cluster --name "$CLUSTER" --config local/kind-calico.yaml --wait 120s || true
fi
KC="${TMPDIR:-/tmp}/${CLUSTER}-kubeconfig"
kind export kubeconfig --name "$CLUSTER" --kubeconfig "$KC" >/dev/null
export KUBECONFIG="$KC"

log "安装 Calico"
curl -fsSL https://raw.githubusercontent.com/projectcalico/calico/v3.30.3/manifests/calico.yaml \
  | sed 's#192.168.0.0/16#10.244.0.0/16#g' \
  | kubectl apply -f - >/dev/null
kubectl -n kube-system rollout status ds/calico-node --timeout=300s
kubectl -n kube-system rollout status deploy/calico-kube-controllers --timeout=300s
kubectl wait --for=condition=Ready node --all --timeout=180s >/dev/null

log "创建测试命名空间与服务端"
kubectl create namespace np-test --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl create namespace higress-system --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl create namespace np-denied --dry-run=client -o yaml | kubectl apply -f - >/dev/null

kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: server-conf
  namespace: np-test
data:
  default.conf: |
    server {
      listen 8080;
      location / {
        return 200 "ok\n";
      }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: server
  namespace: np-test
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
      role: server
  template:
    metadata:
      labels:
        app: web
        role: server
    spec:
      containers:
        - name: nginx
          image: nginx:1.27-alpine
          ports:
            - name: http
              containerPort: 8080
          volumeMounts:
            - name: conf
              mountPath: /etc/nginx/conf.d
          readinessProbe:
            httpGet:
              path: /
              port: http
            periodSeconds: 2
            failureThreshold: 3
          livenessProbe:
            httpGet:
              path: /
              port: http
            periodSeconds: 5
          resources:
            requests:
              cpu: 20m
              memory: 32Mi
            limits:
              cpu: 200m
              memory: 128Mi
      volumes:
        - name: conf
          configMap:
            name: server-conf
---
apiVersion: v1
kind: Service
metadata:
  name: server
  namespace: np-test
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 8080
      targetPort: http
EOF

log "应用与生产等价的策略：默认拒绝 + 同命名空间 + higress-system 放行"
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: np-test
spec:
  podSelector: {}
  policyTypes: ["Ingress", "Egress"]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-server-ingress
  namespace: np-test
spec:
  podSelector:
    matchLabels:
      app: web
  policyTypes: ["Ingress"]
  ingress:
    - from:
        - podSelector: {}
      ports:
        - protocol: TCP
          port: 8080
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: higress-system
      ports:
        - protocol: TCP
          port: 8080
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-client-egress
  namespace: np-test
spec:
  podSelector:
    matchLabels:
      app: client
  policyTypes: ["Egress"]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    - to:
        - podSelector:
            matchLabels:
              app: web
      ports:
        - protocol: TCP
          port: 8080
EOF

log "等待 server 就绪（这一步同时验证 kubelet 探针是否被策略挡住）"
if kubectl -n np-test wait --for=condition=Ready pod -l role=server --timeout=60s >/dev/null 2>&1; then
  ok "server Ready，kubelet 探针未被 NetworkPolicy 阻断"
else
  bad "server 未 Ready；探针很可能被默认拒绝挡住"
  kubectl -n np-test describe pod -l role=server | grep -A3 -i 'unhealthy\|readiness\|events' | tail -20 || true
  echo "如需放行节点探针，增加 ipBlock（示例见 docs/delivery/fullstack/runbook.md）"
fi

log "启动客户端"
kubectl -n np-test run allowed --image=curlimages/curl:8.12.1 --labels=app=client \
  --restart=Never --command -- sleep 3600 >/dev/null
kubectl -n higress-system run allowed-higress --image=curlimages/curl:8.12.1 --labels=app=client \
  --restart=Never --command -- sleep 3600 >/dev/null
kubectl -n np-denied run denied --image=curlimages/curl:8.12.1 --labels=app=client \
  --restart=Never --command -- sleep 3600 >/dev/null
for ns in np-test higress-system np-denied; do
  kubectl -n "$ns" wait --for=condition=Ready pod -l app=client --timeout=90s >/dev/null
done

log "连通性验证"
if kubectl -n np-test exec allowed -- curl -fsS --max-time 3 http://server.np-test.svc:8080/ >/dev/null; then
  ok "同命名空间客户端放行"
else
  bad "同命名空间客户端被错误拒绝"
fi

if kubectl -n higress-system exec allowed-higress -- curl -fsS --max-time 3 http://server.np-test.svc:8080/ >/dev/null; then
  ok "higress-system 跨命名空间放行"
else
  bad "higress-system 被错误拒绝"
fi

if kubectl -n np-denied exec denied -- curl -fsS --max-time 3 http://server.np-test.svc:8080/ >/dev/null 2>&1; then
  bad "np-denied 未被拒绝（CNI 可能不执行 NetworkPolicy）"
else
  ok "其他命名空间按预期拒绝"
fi

if [[ "$FAIL" -eq 0 ]]; then
  echo
  echo "NetworkPolicy 实测通过"
else
  echo
  echo "NetworkPolicy 实测失败，保留集群 ${CLUSTER} 供排查"
  exit 1
fi
