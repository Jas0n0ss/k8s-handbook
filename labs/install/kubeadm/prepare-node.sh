#!/usr/bin/env bash
# 在每台节点（控制面和工作节点）上执行，准备 kubeadm 所需环境。
# 适用：RHEL / Rocky / AlmaLinux 9 及以上。Debian/Ubuntu 用 labs/start/environment/prepare-node-ubuntu.sh。
# 用法：sudo ./prepare-node.sh [kubernetes 小版本，默认 v1.37]
set -euo pipefail

K8S_MINOR="${1:-v1.37}"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 或 sudo 运行" >&2
  exit 1
fi

echo "== 1. 关闭 swap（kubelet 默认要求；也可按官方文档开启 swap 支持）"
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab

echo "== 2. 内核模块与网络参数"
cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
modprobe overlay
modprobe br_netfilter

cat > /etc/sysctl.d/99-kubernetes.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system >/dev/null

echo "== 3. SELinux 设为 permissive（kubeadm 官方文档的做法）"
if command -v setenforce >/dev/null; then
  setenforce 0 || true
  sed -i 's/^SELINUX=enforcing$/SELINUX=permissive/' /etc/selinux/config
fi

echo "== 4. 时间同步"
dnf install -y chrony
systemctl enable --now chronyd

echo "== 5. 安装 containerd（Docker 官方仓库的 containerd.io）"
dnf install -y dnf-plugins-core
dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
dnf install -y containerd.io
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml
# kubelet 与容器运行时必须使用同一个 cgroup 驱动（systemd）
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
systemctl enable --now containerd
systemctl restart containerd

echo "== 6. 安装 kubeadm / kubelet / kubectl（pkgs.k8s.io，${K8S_MINOR}）"
cat > /etc/yum.repos.d/kubernetes.repo <<EOF
[kubernetes]
name=Kubernetes
baseurl=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/repodata/repomd.xml.key
exclude=kubelet kubeadm kubectl cri-tools kubernetes-cni
EOF
dnf install -y kubelet kubeadm kubectl --disableexcludes=kubernetes
systemctl enable --now kubelet

echo "== 7. crictl 指向 containerd"
cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
EOF

echo "== 完成。防火墙端口要求见 https://kubernetes.io/docs/reference/networking/ports-and-protocols/"
kubeadm version -o short
