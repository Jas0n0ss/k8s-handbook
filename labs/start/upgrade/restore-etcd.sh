#!/usr/bin/env bash
# 单控制面（堆叠 etcd）集群：用快照恢复 etcd。快照之后写入的数据会全部丢失。
# 用法：sudo ./restore-etcd.sh /var/backups/etcd-2026-12-01-100000.db
set -euo pipefail
SNAP="${1:?用法: restore-etcd.sh <快照文件>}"
command -v etcdutl >/dev/null || { echo "先运行 install-etcdutl.sh 安装 etcdutl" >&2; exit 1; }

etcdutl snapshot status "$SNAP" -w table

echo "== 停止控制面静态 Pod"
mkdir -p /etc/kubernetes/manifests.stopped
mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/manifests.stopped/
# 等待 kubelet 停掉 apiserver 和 etcd 容器
for _ in $(seq 1 30); do
  crictl ps --name 'etcd|kube-apiserver' -q | grep -q . || break
  sleep 2
done

echo "== 恢复数据目录"
mv /var/lib/etcd "/var/lib/etcd.broken.$(date +%s)"
etcdutl snapshot restore "$SNAP" --data-dir /var/lib/etcd

echo "== 启动控制面"
mv /etc/kubernetes/manifests.stopped/*.yaml /etc/kubernetes/manifests/
rmdir /etc/kubernetes/manifests.stopped
echo "约 1 分钟后执行 kubectl get nodes 验证。"
