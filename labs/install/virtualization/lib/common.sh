#!/usr/bin/env bash
# 共享函数：日志、下载、cloud-init ISO、guest 镜像映射、IP 计算。
set -euo pipefail

log()  { printf '\033[1;34m[lab]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

require_cmd() {
  # dry-run 只打印命令，不要求本机真的装了 qm/govc/vmrun。
  [ "${DRY_RUN:-0}" = "1" ] && return 0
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

default_guest_user() {
  # 各发行版 cloud 镜像的默认账号；可以用 GUEST_USER 覆盖。
  case "${GUEST:-}" in
    rocky) echo rocky ;;
    ubuntu) echo ubuntu ;;
    openeuler) echo openeuler ;;
    *) echo "" ;;
  esac
}

guest_image_basename() {
  case "${GUEST:-}" in
    rocky) echo "rocky-9-cloud.qcow2" ;;
    ubuntu) echo "ubuntu-noble-cloud.qcow2" ;;
    openeuler) echo "openeuler-24.03-lts-cloud.qcow2" ;;
    *) die "guest 必须是 rocky、ubuntu、openeuler 或 talos，当前是：${GUEST:-}" ;;
  esac
}

guest_image_url() {
  case "${GUEST:-}" in
    rocky) echo "${ROCKY_IMAGE_URL:?缺少 ROCKY_IMAGE_URL}" ;;
    ubuntu) echo "${UBUNTU_IMAGE_URL:?缺少 UBUNTU_IMAGE_URL}" ;;
    openeuler) echo "${OPENEULER_IMAGE_URL:?缺少 OPENEULER_IMAGE_URL}" ;;
    *) die "guest 必须是 rocky、ubuntu、openeuler 或 talos，当前是：${GUEST:-}" ;;
  esac
}

prepare_guest_qcow() {
  # prepare_guest_qcow <缓存目录>：下载并解压 qcow2，结果写入全局 QCOW_IMAGE。
  local dir="$1" name url target
  name="$(guest_image_basename)"
  url="$(guest_image_url)"
  target="$dir/$name"
  run mkdir -p "$dir"

  if [ -s "$target" ]; then
    log "使用已缓存镜像：$target"
    QCOW_IMAGE="$target"
    return 0
  fi

  case "$url" in
    *.xz)
      download "$url" "$target.xz"
      if [ ! -s "$target" ]; then
        require_cmd xz
        run xz -dkf "$target.xz"
      fi
      ;;
    *)
      download "$url" "$target"
      ;;
  esac
  # shellcheck disable=SC2034  # provider 通过全局变量读取
  QCOW_IMAGE="$target"
}

guest_vmx_guestos() {
  # VMware Workstation/Fusion 的 guestOS 标识。
  case "${GUEST:-}" in
    rocky) echo "rockylinux-64" ;;
    ubuntu) echo "ubuntu-64" ;;
    openeuler) echo "other4xlinux-64" ;;
    *) echo "other4xlinux-64" ;;
  esac
}

guest_esxi_ostype() {
  # govc / ESXi 的 -g 参数；openEuler 与 RHEL 9 同源，按 rhel9 处理。
  case "${GUEST:-}" in
    rocky) echo "rhel9_64Guest" ;;
    ubuntu) echo "ubuntu64Guest" ;;
    openeuler) echo "rhel9_64Guest" ;;
    *) echo "other4xLinux64Guest" ;;
  esac
}

ip_at() {
  # ip_at <base> <offset>：只处理 IPv4 最后一段，适合 /24 实验网。
  local base="$1" offset="$2"
  local a b c d
  IFS=. read -r a b c d <<<"$base"
  printf '%s.%s.%s.%s\n' "$a" "$b" "$c" "$((d + offset))"
}

seed_iso() {
  # seed_iso <目录> <主机名> <SSH 公钥> [登录用户]
  local dir="$1" host="$2" key="$3" user="${4:-${GUEST_USER:-rocky}}"
  local admin_group="wheel"
  [ "$user" = "ubuntu" ] && admin_group="sudo"
  if [ "$DRY_RUN" = "1" ]; then
    printf '+ cloud-init seed: %s/seed.iso (user=%s host=%s)
' "$dir" "$user" "$host"
    return 0
  fi
  mkdir -p "$dir"
  cat >"$dir/user-data" <<YAML
#cloud-config
hostname: ${host}
manage_etc_hosts: true
users:
  - name: ${user}
    sudo: ALL=(ALL) NOPASSWD:ALL
    groups: ${admin_group}
    shell: /bin/bash
    lock_passwd: true
    ssh_authorized_keys:
      - ${key}
ssh_pwauth: false
disable_root: true
package_update: false
runcmd:
  - [ sh, -c, "command -v qemu-guest-agent >/dev/null 2>&1 && systemctl enable --now qemu-guest-agent || true" ]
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
  # dry-run 不读公钥，CI 与无 SSH 环境也能验证参数流程。
  [ "${DRY_RUN:-0}" = "1" ] && return 0
  [ -n "${SSH_PUBLIC_KEY:-}" ] || die "请设置 SSH_PUBLIC_KEY（默认读取 ~/.ssh/id_ed25519.pub）"
  [ -s "$SSH_PUBLIC_KEY" ] || die "SSH 公钥不存在：$SSH_PUBLIC_KEY"
}
