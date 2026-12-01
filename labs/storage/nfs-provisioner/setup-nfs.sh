#!/usr/bin/env bash
# 在 NFS 服务器（示例 192.168.2.101，RHEL/Rocky/CentOS）上搭建 NFS 共享。
# 用法：sudo ./setup-nfs.sh [共享目录] [允许访问的网段]
set -euo pipefail

EXPORT_DIR="${1:-/nfs}"
CLIENT_CIDR="${2:-192.168.2.0/24}"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 或 sudo 运行" >&2
  exit 1
fi

dnf install -y nfs-utils || yum install -y nfs-utils

mkdir -p "$EXPORT_DIR"
chown nobody:nobody "$EXPORT_DIR"
chmod 0777 "$EXPORT_DIR"

# 追加而不是覆盖 /etc/exports，重复执行也不会写入重复行
LINE="$EXPORT_DIR $CLIENT_CIDR(rw,sync,no_subtree_check,no_root_squash)"
grep -qxF "$LINE" /etc/exports 2>/dev/null || echo "$LINE" >> /etc/exports

systemctl enable --now nfs-server
exportfs -ra

# 开启防火墙时放行 NFS
if systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --add-service={nfs,rpc-bind,mountd}
  firewall-cmd --reload
fi

exportfs -v
