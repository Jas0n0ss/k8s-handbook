#!/usr/bin/env bash
# 在控制面节点上为 kubeadm 集群的 etcd 做快照（不需要在节点上安装 etcdctl）。
# 借用 etcd 静态 Pod 里的 etcdctl/etcdutl，快照写到 hostPath 挂载的 /var/lib/etcd 下，再移到 /var/backups。
# 用法：sudo ./etcd-snapshot.sh            文章：https://k8s-handbook.pages.dev/start/upgrade
set -euo pipefail

NODE="$(hostname)"
POD="etcd-${NODE}"
NAME="etcd-$(date +%F-%H%M%S).db"
export KUBECONFIG=/etc/kubernetes/admin.conf

kubectl -n kube-system exec "$POD" -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save "/var/lib/etcd/${NAME}"

kubectl -n kube-system exec "$POD" -- etcdutl snapshot status "/var/lib/etcd/${NAME}" -w table

mkdir -p /var/backups
mv "/var/lib/etcd/${NAME}" "/var/backups/${NAME}"
ls -lh "/var/backups/${NAME}"
echo "快照已保存到 /var/backups/${NAME}，请复制到集群外。"
