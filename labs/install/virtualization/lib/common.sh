#!/usr/bin/env bash
# 共享函数：日志、下载、云初始化 ISO、IP 计算。
set -euo pipefail

log()  { printf '\033[1;34m[lab]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"
}

run() {
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf '+ '; printf '%q ' "$@"; printf '\n'
  else
    "$@"
  fi
}

download() {
  local url="$1" dest="$2"
  if [ -s "$dest" ]; then
    log "使用已缓存镜像：$dest"
    return 0
  fi
  require_cmd curl
  mkdir -p "$(dirname "$dest")"
  log "下载：$url"
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf '+ curl -fL --retry 3 -o %q %q\n' "$dest" "$url"
    return 0
  fi
  curl -fL --retry 3 --connect-timeout 15 -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
}

ip_at() {
  # ip_at <base> <offset>：只处理 IPv4 最后一段，适合 /24 实验网。
  local base="$1" offset="$2"
  local a b c d
  IFS=. read -r a b c d <<<"$base"
  printf '%s.%s.%s.%s\n' "$a" "$b" "$c" "$((d + offset))"
}

seed_iso() {
  # seed_iso <dir> <hostname> <ssh-public-key>
  local dir="$1" host="$2" key="$3"
  mkdir -p "$dir"
  cat >"$dir/user-data" <<YAML
#cloud-config
hostname: ${host}
manage_etc_hosts: true
users:
  - name: rocky
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${key}
ssh_pwauth: false
package_update: false
runcmd:
  - [ systemctl, enable, --now, qemu-guest-agent ]
YAML
  cat >"$dir/meta-data" <<YAML
instance-id: ${host}
local-hostname: ${host}
YAML
  if command -v cloud-localds >/dev/null 2>&1; then
    run cloud-localds "$dir/seed.iso" "$dir/user-data" "$dir/meta-data"
  elif command -v genisoimage >/dev/null 2>&1; then
    run genisoimage -quiet -output "$dir/seed.iso" -volid cidata -joliet -rock "$dir/user-data" "$dir/meta-data"
  elif command -v xorriso >/dev/null 2>&1; then
    run xorriso -as mkisofs -quiet -output "$dir/seed.iso" -volid cidata -joliet -rock "$dir/user-data" "$dir/meta-data"
  else
    die "生成 cloud-init ISO 需要 cloud-localds、genisoimage 或 xorriso"
  fi
}

check_ssh_key() {
  [ -n "${SSH_PUBLIC_KEY:-}" ] || die "请设置 SSH_PUBLIC_KEY（默认读取 ~/.ssh/id_ed25519.pub）"
  [ -s "$SSH_PUBLIC_KEY" ] || die "SSH 公钥不存在：$SSH_PUBLIC_KEY"
}
