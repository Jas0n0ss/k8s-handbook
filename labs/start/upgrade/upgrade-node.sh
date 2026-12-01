#!/usr/bin/env bash
# 升级单个节点上的 kubeadm / kubelet / kubectl（Ubuntu，pkgs.k8s.io 源）。
# 第一台控制面：sudo ./upgrade-node.sh 1.37.3 apply
# 其余控制面和 worker：sudo ./upgrade-node.sh 1.37.3 node
# worker 执行前先在管理机上 kubectl drain，执行后 kubectl uncordon。
set -euo pipefail
VER="${1:?用法: upgrade-node.sh <目标版本如 1.37.3> <apply|node>}"
MODE="${2:?第二个参数为 apply（第一台控制面）或 node（其余节点）}"
MINOR="v${VER%.*}"

echo "== 切换软件源到 ${MINOR}"
sed -i -E "s#core:/stable:/v[0-9]+\.[0-9]+/deb#core:/stable:/${MINOR}/deb#" /etc/apt/sources.list.d/kubernetes.list
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${MINOR}/deb/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
apt-get update -qq
PKG="$(apt-cache madison kubeadm | awk -v v="$VER" '$3 ~ "^"v"-" {print $3; exit}')"
[ -n "$PKG" ] || { echo "仓库里找不到 kubeadm ${VER}" >&2; exit 1; }
echo "包版本：$PKG"

echo "== 升级 kubeadm"
apt-mark unhold kubeadm >/dev/null
apt-get install -y -qq "kubeadm=${PKG}"
apt-mark hold kubeadm >/dev/null
kubeadm version -o short

if [ "$MODE" = "apply" ]; then
  kubeadm upgrade plan "v${VER}"
  kubeadm upgrade apply "v${VER}" --yes
else
  kubeadm upgrade node
fi

echo "== 升级 kubelet / kubectl"
apt-mark unhold kubelet kubectl >/dev/null
apt-get install -y -qq "kubelet=${PKG}" "kubectl=${PKG}"
apt-mark hold kubelet kubectl >/dev/null
systemctl daemon-reload
systemctl restart kubelet
echo "完成：$(kubelet --version)"
