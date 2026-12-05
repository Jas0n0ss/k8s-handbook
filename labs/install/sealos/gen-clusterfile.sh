#!/usr/bin/env bash
# 生成 Clusterfile，并把网段改成实验环境约定的值；kube-proxy 保持 IPVS
# 用法：SSH_PASSWD='ChangeMe-root' bash gen-clusterfile.sh
#       （改用密钥：先 ssh-copy-id 到所有节点，再加 SSH_PK=/root/.ssh/id_ed25519）
set -euo pipefail

REGISTRY="${REGISTRY:-docker.io/labring}"   # 国内可换成 registry.cn-shanghai.aliyuncs.com/labring
K8S_IMAGE="${REGISTRY}/kubernetes:v1.33.6"   # labring/kubernetes 目前最高只到 v1.33.x
HELM_IMAGE="${REGISTRY}/helm:v3.19.2"
MASTERS="192.168.2.11,192.168.2.12,192.168.2.13"
NODES="192.168.2.21,192.168.2.22"

auth=()
if [[ -n "${SSH_PK:-}" ]]; then
  auth=(--pk "${SSH_PK}")
else
  auth=(--passwd "${SSH_PASSWD:?请设置 SSH_PASSWD 或 SSH_PK}")
fi

sealos gen "${K8S_IMAGE}" "${HELM_IMAGE}" \
  --masters "${MASTERS}" --nodes "${NODES}" "${auth[@]}" > Clusterfile

# Pod / Service 网段与实验环境约定保持一致（Sealos 默认 100.64.0.0/10 与 10.96.0.0/22）
sed -i -E 's#^(\s*)podSubnet: .*#\1podSubnet: 10.244.0.0/16#; s#^(\s*)serviceSubnet: .*#\1serviceSubnet: 10.96.0.0/12#' Clusterfile

echo "== 检查关键字段"
grep -nE 'podSubnet|serviceSubnet|^mode:|10\.103\.97\.2' Clusterfile
if ! grep -qE '^mode: "?ipvs"?' Clusterfile; then
  echo "警告：KubeProxyConfiguration 不是 ipvs，请手动确认后再 apply" >&2
  exit 1
fi
echo "Clusterfile 已生成，确认无误后执行：sealos apply -f Clusterfile"
