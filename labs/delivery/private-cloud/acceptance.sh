#!/usr/bin/env bash
# 按层验收：每一项打印 PASS / FAIL，最后给出失败数，退出码等于失败数（0 为全部通过）
#   bash labs/delivery/private-cloud/acceptance.sh
set -uo pipefail

INGRESS_IP=${INGRESS_IP:-192.168.2.210}
fail=0

check() {
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s\n' "$name"
    fail=$((fail + 1))
  fi
}

# shellcheck disable=SC2329  # 通过 check 间接调用
none() { [ -z "$("$@" 2>/dev/null)" ]; }

echo "[第 1-2 层] 节点与控制平面"
check "所有节点 Ready" none sh -c "kubectl get nodes --no-headers | awk '\$2 !~ /^Ready/'"
check "所有节点 kubelet 版本一致" sh -c "[ \$(kubectl get nodes -o jsonpath='{.items[*].status.nodeInfo.kubeletVersion}' | tr ' ' '\n' | sort -u | wc -l) -eq 1 ]"
check "API Server /readyz" kubectl get --raw=/readyz
check "kube-system 无异常 Pod" none sh -c "kubectl -n kube-system get pods --no-headers | awk '\$3 != \"Running\" && \$3 != \"Completed\"'"

echo "[第 3 层] 网络、负载均衡、入口"
check "CoreDNS 能解析 kubernetes.default" kubectl run dnscheck --rm -i --restart=Never --image=busybox:1.38 --quiet -- nslookup kubernetes.default
check "MetalLB 地址池存在" kubectl -n metallb-system get ipaddresspool homelab-ip-pool
check "Traefik 拿到 ${INGRESS_IP}" sh -c "[ \"\$(kubectl -n traefik-system get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}')\" = \"${INGRESS_IP}\" ]"
check "默认 IngressClass 为 traefik" sh -c "kubectl get ingressclass traefik -o jsonpath='{.metadata.annotations.ingressclass\.kubernetes\.io/is-default-class}' | grep -q true"

echo "[第 4 层] 存储"
check "存在默认 StorageClass" sh -c "kubectl get sc -o jsonpath='{.items[*].metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' | grep -q true"
check "StorageClass nfs-csi 存在" kubectl get sc nfs-csi
check "集群内无 Pending PVC" none sh -c "kubectl get pvc -A --no-headers | awk '\$3 != \"Bound\"'"

echo "[第 5 层] 指标"
check "metrics.k8s.io 可用" kubectl get --raw=/apis/metrics.k8s.io/v1beta1/nodes
check "kubectl top nodes" kubectl top nodes

echo "[端到端] smoke 命名空间（先 kubectl apply -f smoke-test.yaml）"
if kubectl get ns smoke >/dev/null 2>&1; then
  check "web 两个副本就绪" kubectl -n smoke rollout status deploy/web --timeout=120s
  check "两个副本在不同节点" sh -c "[ \$(kubectl -n smoke get pods -l app=web -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u | wc -l) -eq 2 ]"
  check "共享卷里有两行记录" sh -c "[ \$(kubectl -n smoke exec deploy/web -- cat /usr/share/nginx/html/index.html | wc -l) -ge 2 ]"
  check "Ingress smoke.home.arpa 返回 200" sh -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: smoke.home.arpa' http://${INGRESS_IP}/)\" = 200 ]"
  LB=$(kubectl -n smoke get svc web-lb -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
  check "LoadBalancer ${LB:-<pending>} 返回 200" sh -c "[ -n \"$LB\" ] && [ \"\$(curl -s -o /dev/null -w '%{http_code}' http://$LB/)\" = 200 ]"
else
  echo "  SKIP  未部署 smoke-test.yaml"
fi

echo
if [ "$fail" -eq 0 ]; then echo "全部通过"; else echo "失败 $fail 项"; fi
exit "$fail"
