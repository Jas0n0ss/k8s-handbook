#!/usr/bin/env bash
# 生成 Cosign 密钥，写入 tekton-pipelines/cosign-key。已存在则跳过。
set -euo pipefail
cd "$(dirname "$0")"

NS="${NS:-tekton-pipelines}"
PASSWORD="${COSIGN_PASSWORD:-ChangeMe-Cosign}"
VERSION="${COSIGN_VERSION:-v3.1.6}"

if kubectl -n "$NS" get secret cosign-key >/dev/null 2>&1; then
  echo "cosign-key 已存在，跳过生成"
  exit 0
fi
if [[ ! -f cosign.key ]]; then
  docker run --rm -v "$PWD:/keys" -w /keys -e COSIGN_PASSWORD="$PASSWORD" \
    "ghcr.io/sigstore/cosign/cosign:${VERSION}" generate-key-pair
fi

kubectl -n "$NS" create secret generic cosign-key \
  --from-file=cosign.key \
  --from-file=cosign.pub \
  --from-literal=password="$PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -
echo "已写入 ${NS}/cosign-key"
