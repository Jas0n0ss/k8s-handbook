#!/usr/bin/env bash
# 在每个工作节点上准备 OpenEBS LVM 需要的卷组 lvmvg。
# 有空闲磁盘时：sudo ./prepare-lvm-vg.sh /dev/sdb
# 实验环境没有空闲磁盘时，不带参数运行会用一个 20G 的 loop 文件模拟（重启后需重新挂载）
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "请用 root 或 sudo 运行" >&2; exit 1; }
apt-get install -y -qq lvm2 >/dev/null 2>&1 || dnf install -y -q lvm2
modprobe dm-snapshot
if vgs lvmvg >/dev/null 2>&1; then echo "卷组 lvmvg 已存在"; vgs lvmvg; exit 0; fi
DEV="${1:-}"
if [ -z "$DEV" ]; then
  truncate -s 20G /var/lib/openebs-lvm.img
  DEV=$(losetup --find --show /var/lib/openebs-lvm.img)
fi
pvcreate "$DEV"
vgcreate lvmvg "$DEV"
vgs lvmvg
