#!/usr/bin/env bash
# 在部署节点（cp-1）上以 root 执行：生成密钥、推送到所有节点、检查免密和时间同步
# 用法：bash prepare-node.sh
set -euo pipefail

NODES=(192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22)

[[ -f ~/.ssh/id_ed25519 ]] || ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519

for ip in "${NODES[@]}"; do
  ssh-copy-id -i ~/.ssh/id_ed25519.pub "root@${ip}"
done

fail=0
for ip in "${NODES[@]}"; do
  if out=$(ssh -o BatchMode=yes "root@${ip}" \
      'echo "$(hostname) ntp=$(timedatectl show -p NTPSynchronized --value) swap=$(swapon --noheadings | wc -l)"'); then
    echo "${ip} ${out}"
  else
    echo "${ip} 免密失败"
    fail=1
  fi
done
exit "${fail}"
