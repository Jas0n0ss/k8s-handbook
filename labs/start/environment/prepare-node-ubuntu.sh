#!/usr/bin/env bash
# 节点准备脚本（Ubuntu 22.04 / 24.04）：在每台节点上以 root 执行。
# 文章：https://k8s-handbook.pages.dev/start/environment
# 用法：sudo ./prepare-node-ubuntu.sh [kubernetes 小版本，默认 v1.37] [是否配置国内镜像 mirror=yes|no，默认 no]
set -euo pipefail

K8S_MINOR="${1:-v1.37}"
MIRROR="${2:-no}"

[ "$(id -u)" -eq 0 ] || { echo "请用 root 或 sudo 运行" >&2; exit 1; }

echo "== 1/7 关闭 swap"
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab

echo "== 2/7 内核模块"
cat > /etc/modules-load.d/k8s.conf <<'CONF'
overlay
br_netfilter
CONF
modprobe overlay
modprobe br_netfilter

echo "== 3/7 内核参数"
cat > /etc/sysctl.d/99-kubernetes-cri.conf <<'CONF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
CONF
sysctl --system >/dev/null

echo "== 4/7 时间同步"
apt-get update -qq
apt-get install -y -qq chrony ca-certificates curl gpg apt-transport-https >/dev/null
systemctl enable --now chrony

echo "== 5/7 containerd"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
apt-get update -qq
apt-get install -y -qq containerd.io >/dev/null
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml
# kubelet 与 containerd 必须使用同一个 cgroup 驱动
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
# 启用 /etc/containerd/certs.d 下的镜像仓库配置（containerd 1.7 用双引号，2.x 用单引号）
sed -i -E "s#config_path = (''|\"\")#config_path = '/etc/containerd/certs.d'#" /etc/containerd/config.toml

if [ "$MIRROR" = "yes" ]; then
  mkdir -p /etc/containerd/certs.d/docker.io /etc/containerd/certs.d/registry.k8s.io
  cat > /etc/containerd/certs.d/docker.io/hosts.toml <<'CONF'
server = "https://registry-1.docker.io"

[host."https://docker.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
CONF
  cat > /etc/containerd/certs.d/registry.k8s.io/hosts.toml <<'CONF'
server = "https://registry.k8s.io"

[host."https://k8s.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
CONF
fi
systemctl enable containerd
systemctl restart containerd

echo "== 6/7 kubeadm / kubelet / kubectl (${K8S_MINOR})"
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" > /etc/apt/sources.list.d/kubernetes.list
apt-get update -qq
apt-get install -y -qq kubelet kubeadm kubectl >/dev/null
apt-mark hold kubelet kubeadm kubectl >/dev/null
systemctl enable --now kubelet

echo "== 7/7 crictl"
cat > /etc/crictl.yaml <<'CONF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
CONF

echo "== 完成"
kubeadm version -o short
containerd --version
