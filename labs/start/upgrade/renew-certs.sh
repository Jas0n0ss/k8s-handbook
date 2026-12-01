#!/usr/bin/env bash
# 不升级版本、只续期 kubeadm 证书（在每台控制面节点上执行）。
set -euo pipefail
kubeadm certs check-expiration
# 同时续期 /etc/kubernetes/pki 下的证书和 kubeconfig 文件中内嵌的客户端证书
kubeadm certs renew all
# 静态 Pod 不会自动加载新证书：把清单移走再放回，让 kubelet 重建控制面
mkdir -p /etc/kubernetes/manifests.tmp
mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/manifests.tmp/
sleep 20
mv /etc/kubernetes/manifests.tmp/*.yaml /etc/kubernetes/manifests/
rmdir /etc/kubernetes/manifests.tmp
# 管理员 kubeconfig 也已续期，覆盖当前用户的副本
if [ -n "${SUDO_USER:-}" ]; then
  cp /etc/kubernetes/admin.conf "/home/${SUDO_USER}/.kube/config"
  chown "${SUDO_USER}:" "/home/${SUDO_USER}/.kube/config"
fi
sleep 40
kubeadm certs check-expiration
