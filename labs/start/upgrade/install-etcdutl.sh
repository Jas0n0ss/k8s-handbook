#!/usr/bin/env bash
# 在节点上安装与集群 etcd 同版本的 etcdutl（恢复快照时 etcd 已停止，无法借用 Pod 里的工具）。
# 用法：sudo ./install-etcdutl.sh [etcd 版本，默认取 etcd 静态 Pod 清单中的版本]
set -euo pipefail
VER="${1:-$(grep -oE 'etcd:[0-9.]+' /etc/kubernetes/manifests/etcd.yaml | head -1 | cut -d: -f2)}"
ARCH=$(uname -m); case "$ARCH" in x86_64) ARCH=amd64;; aarch64) ARCH=arm64;; esac
TMP=$(mktemp -d)
curl -fsSL "https://github.com/etcd-io/etcd/releases/download/v${VER}/etcd-v${VER}-linux-${ARCH}.tar.gz" | tar xz -C "$TMP"
install -m 0755 "$TMP/etcd-v${VER}-linux-${ARCH}/etcdutl" /usr/local/bin/etcdutl
install -m 0755 "$TMP/etcd-v${VER}-linux-${ARCH}/etcdctl" /usr/local/bin/etcdctl
rm -rf "$TMP"
etcdutl version
