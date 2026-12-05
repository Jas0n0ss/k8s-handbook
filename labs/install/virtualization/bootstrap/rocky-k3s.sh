#!/usr/bin/env bash
# 在已创建的 Rocky / Ubuntu / openEuler 主机上装一个 k3s 集群（可选）。
# 用法：LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" ./rocky-k3s.sh
#       Ubuntu / openEuler 节点加 SSH_USER=ubuntu / SSH_USER=openeuler
set -euo pipefail

LAB_IPS="${LAB_IPS:?请设置 LAB_IPS，例如 \"192.168.2.11 192.168.2.12 192.168.2.13\"}"
SSH_USER="${SSH_USER:-rocky}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
K3S_VERSION="${K3S_VERSION:-}"
K3S_EXEC_SERVER="${K3S_EXEC_SERVER:-server --cluster-init --write-kubeconfig-mode 644}"

read -r -a IPS <<<"$(echo "$LAB_IPS" | tr ',' ' ')"
FIRST="${IPS[0]}"
ssh_to() {
  local host="$1"; shift
  ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -i "$SSH_KEY" "${SSH_USER}@${host}" "$@"
}

log() { printf '\033[1;34m[k3s]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

command -v ssh >/dev/null || die "缺少 ssh"
[ "${#IPS[@]}" -ge 1 ] || die "LAB_IPS 为空"

VERSION_ENV=""
if [ -n "$K3S_VERSION" ]; then VERSION_ENV="INSTALL_K3S_VERSION='${K3S_VERSION}'"; fi
# k3s-selinux 只发布了 RHEL/CentOS 系 RPM；openEuler 上跳过，避免安装脚本找不到对应仓库。
if ssh_to "$FIRST" "test -f /etc/openEuler-release"; then
  VERSION_ENV="${VERSION_ENV} INSTALL_K3S_SKIP_SELINUX_RPM=true"
fi

log "首节点 $FIRST 安装 k3s server"
ssh_to "$FIRST" "curl -sfL https://get.k3s.io | ${VERSION_ENV} INSTALL_K3S_EXEC='${K3S_EXEC_SERVER}' sh -"
TOKEN=$(ssh_to "$FIRST" "sudo cat /var/lib/rancher/k3s/server/node-token")
[ -n "$TOKEN" ] || die "读取 node-token 失败"

for ip in "${IPS[@]:1}"; do
  log "节点 $ip 加入集群"
  ssh_to "$ip" "curl -sfL https://get.k3s.io | ${VERSION_ENV} K3S_URL='https://${FIRST}:6443' K3S_TOKEN='${TOKEN}' sh -"
done

mkdir -p "$HOME/.kube"
ssh_to "$FIRST" "sudo cat /etc/rancher/k3s/k3s.yaml" >"$HOME/.kube/k3s-lab.yaml"
sed -i.bak "s/127.0.0.1/${FIRST}/g" "$HOME/.kube/k3s-lab.yaml" 2>/dev/null || true
log "kubeconfig: $HOME/.kube/k3s-lab.yaml"
log "验证：KUBECONFIG=$HOME/.kube/k3s-lab.yaml kubectl get nodes -o wide"
