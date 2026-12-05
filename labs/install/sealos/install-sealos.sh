#!/usr/bin/env bash
# 在第一台控制面（cp-1）上以 root 执行：下载并安装 sealos CLI
# 用法：bash install-sealos.sh            # 默认 v5.1.1
#       SEALOS_VERSION=5.1.1 bash install-sealos.sh
set -euo pipefail

VERSION="${SEALOS_VERSION:-5.1.1}"
case "$(uname -m)" in
  x86_64)  ARCH=amd64 ;;
  aarch64) ARCH=arm64 ;;
  *) echo "不支持的架构：$(uname -m)"; exit 1 ;;
esac

TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT
curl -fL -o "${TMP}/sealos.tar.gz" \
  "https://github.com/labring/sealos/releases/download/v${VERSION}/sealos_${VERSION}_linux_${ARCH}.tar.gz"
tar -xzf "${TMP}/sealos.tar.gz" -C "${TMP}" sealos
install -m 0755 "${TMP}/sealos" /usr/bin/sealos
sealos version --short
