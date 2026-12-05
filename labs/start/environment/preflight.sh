#!/usr/bin/env bash
# 安装集群前的节点检查：任何一项 FAIL 都不要继续 kubeadm init/join。
# 文章：https://k8s.404x.io/start/environment
set -uo pipefail

fail=0
check() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    printf "  [OK]   %s\n" "$name"
  else
    printf "  [FAIL] %s\n" "$name"
    fail=1
  fi
}

echo "== 系统 =="
check "swap 已关闭" bash -c '! swapon --show | grep -q .'
check "overlay 模块" bash -c 'lsmod | grep -q "^overlay"'
check "br_netfilter 模块" bash -c 'lsmod | grep -q "^br_netfilter"'
check "ip_forward=1" bash -c '[ "$(sysctl -n net.ipv4.ip_forward)" = "1" ]'
check "bridge-nf-call-iptables=1" bash -c '[ "$(sysctl -n net.bridge.bridge-nf-call-iptables)" = "1" ]'
check "主机名唯一且可解析" bash -c 'getent hosts "$(hostname)"'
check "product_uuid 可读（每台必须不同）" test -r /sys/class/dmi/id/product_uuid
check "cgroup v2（v1.35 起 kubelet 默认拒绝 cgroup v1）" bash -c '[ "$(stat -fc %T /sys/fs/cgroup)" = "cgroup2fs" ]'

echo "== 运行时 =="
check "containerd 运行中" systemctl is-active containerd
check "SystemdCgroup = true" grep -q 'SystemdCgroup = true' /etc/containerd/config.toml
check "crictl 能连上 containerd" crictl info

echo "== 组件 =="
check "kubeadm 已安装" command -v kubeadm
check "kubelet 已安装" command -v kubelet
check "kubectl 已安装" command -v kubectl
check "kubelet 已 enable" systemctl is-enabled kubelet

echo "== 时间 =="
check "chrony 已同步" bash -c 'chronyc tracking | grep -q "Leap status *: Normal"'

echo "== 网络 =="
check "能访问 registry.k8s.io（或已配置镜像加速）" bash -c 'curl -sS -m 5 -o /dev/null https://registry.k8s.io/v2/ || test -f /etc/containerd/certs.d/registry.k8s.io/hosts.toml'

if [ "$fail" -eq 0 ]; then echo "全部通过"; else echo "存在 FAIL 项，先修复再安装集群"; fi
exit "$fail"
