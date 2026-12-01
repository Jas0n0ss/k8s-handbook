#!/usr/bin/env bash
# 把一台节点恢复到「已准备好、未加入集群」的状态，用于实验环境推倒重来。
# 会删除本机的 etcd 数据和 kubelet 状态，生产环境不要执行。
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "请用 root 或 sudo 运行" >&2; exit 1; }
kubeadm reset -f
rm -rf /etc/cni/net.d /var/lib/cni /var/lib/etcd
# 清理 CNI 留下的网卡和 iptables 规则
for dev in cni0 flannel.1 vxlan.calico cilium_host cilium_net cilium_vxlan; do
  ip link delete "$dev" 2>/dev/null || true
done
iptables -F && iptables -t nat -F && iptables -t mangle -F && iptables -X
command -v ipvsadm >/dev/null && ipvsadm --clear || true
rm -rf "${SUDO_USER:+/home/$SUDO_USER}/.kube" /root/.kube
echo "已重置。建议 reboot 后再重新 init / join。"
