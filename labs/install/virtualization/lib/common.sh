#!/usr/bin/env bash
# 共享函数：日志、下载、云镜像准备（Rocky / Ubuntu / openEuler）、cloud-init ISO、IP 计算。
set -euo pipefail

log()  { printf '\033[1;34m[lab]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

require_cmd() {
  # dry-run 只打印命令，CI 和没装工具的机器也能检查参数流程。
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

ip_at() {
  # ip_at <base> <offset>：只处理 IPv4 最后一段，适合 /24 实验网。
  local base="$1" offset="$2"
  local a b c d
  IFS=. read -r a b c d <<<"$base"
  printf '%s.%s.%s.%s\n' "$a" "$b" "$c" "$((d + offset))"
}

guest_user() {
  # cloud-init 创建的登录用户；可用 LAB_USER（或旧变量名 GUEST_USER）覆盖。
  if [ -n "${LAB_USER:-}" ]; then echo "$LAB_USER"; return; fi
  if [ -n "${GUEST_USER:-}" ]; then echo "$GUEST_USER"; return; fi
  case "$GUEST" in
    ubuntu) echo ubuntu ;;
    openeuler) echo openeuler ;;
    *) echo rocky ;;
  esac
}

unxz_keep() {
  # unxz_keep <src.xz> <dest>：保留压缩包，解压到 dest（已存在则跳过）。
  local src="$1" dest="$2"
  [ -s "$dest" ] && return 0
  require_cmd xz
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf '+ xz -dc %q > %q\n' "$src" "$dest"
    return 0
  fi
  xz -dc "$src" >"$dest.part"
  mv "$dest.part" "$dest"
}

customize_image() {
  # customize_image <src> <dest> <virt-customize 参数...>：在副本上执行 virt-customize。
  local src="$1" dest="$2"; shift 2
  [ -s "$dest" ] && { log "使用已定制镜像：$dest"; return 0; }
  run cp "$src" "$dest.part"
  run virt-customize -a "$dest.part" "$@"
  run mv "$dest.part" "$dest"
}

cloud_image() {
  # cloud_image <dir> <agent>：准备 Rocky / Ubuntu / openEuler 的 cloud-init qcow2，
  # 结果写入 CLOUD_IMAGE。agent 为 qemu-guest-agent（PVE）或 open-vm-tools（VMware）。
  local dir="$1" agent="$2" url name base
  mkdir -p "$dir"
  case "$GUEST" in
    rocky) url="$ROCKY_IMAGE_URL"; name="rocky-9-cloud" ;;
    ubuntu) url="$UBUNTU_IMAGE_URL"; name="ubuntu-${UBUNTU_RELEASE}-cloud" ;;
    openeuler) url="$OPENEULER_IMAGE_URL"; name="openeuler-${OPENEULER_VERSION}" ;;
    *) die "cloud_image 不支持 guest：$GUEST" ;;
  esac
  base="$dir/$name.qcow2"
  case "$url" in
    *.xz) download "$url" "$base.xz"; unxz_keep "$base.xz" "$base" ;;
    *) download "$url" "$base" ;;
  esac
  CLOUD_IMAGE="$base"

  case "$GUEST" in
    openeuler)
      # openEuler 官方 virtual_machine_img 面向手工登录，不保证带 cloud-init：
      # 先用 virt-customize 装好 cloud-init / growpart / guest agent，再作为模板使用。
      [ "${OPENEULER_CUSTOMIZE:-1}" = "1" ] || return 0
      [ "${DRY_RUN:-0}" = "1" ] || command -v virt-customize >/dev/null 2>&1 || die "openEuler 需要 virt-customize 预装 cloud-init（Debian/PVE: apt install libguestfs-tools；RHEL 系: dnf install guestfs-tools）。镜像已带 cloud-init 时设 OPENEULER_CUSTOMIZE=0 跳过。"
      CLOUD_IMAGE="$dir/$name-cloudinit-${agent}.qcow2"
      customize_image "$base" "$CLOUD_IMAGE" \
        --run-command "dnf -y install cloud-init cloud-utils-growpart ${agent}" \
        --run-command "systemctl enable cloud-init-local.service cloud-init.service cloud-config.service cloud-final.service" \
        --run-command "systemctl enable ${agent/open-vm-tools/vmtoolsd} || true" \
        --run-command "cloud-init clean --logs || true" \
        --selinux-relabel
      ;;
    ubuntu)
      # Ubuntu 云镜像自带 open-vm-tools，但没有 qemu-guest-agent；PVE 上有 virt-customize 就补装。
      [ "$agent" = "qemu-guest-agent" ] || return 0
      if [ "${DRY_RUN:-0}" = "1" ] || command -v virt-customize >/dev/null 2>&1; then
        CLOUD_IMAGE="$dir/$name-qga.qcow2"
        customize_image "$base" "$CLOUD_IMAGE" --install qemu-guest-agent
      else
        warn "未找到 virt-customize：Ubuntu 镜像没有 qemu-guest-agent，PVE 拿不到 guest IP（apt install libguestfs-tools 后重跑，或用静态 IP / DHCP 租约）。"
      fi
      ;;
  esac
}

resized_copy() {
  # resized_copy <src.qcow2> <dest.qcow2>：复制并扩容到 VM_DISK；镜像本身更大时保持原大小。
  local src="$1" dest="$2"
  [ -s "$dest" ] && return 0
  run cp "$src" "$dest.part"
  if [ "${DRY_RUN:-0}" = "1" ]; then
    printf '+ qemu-img resize %q %q\n' "$dest.part" "$VM_DISK"
  else
    qemu-img resize -q "$dest.part" "$VM_DISK" 2>/dev/null || warn "镜像已大于 $VM_DISK，保持原大小"
  fi
  run mv "$dest.part" "$dest"
}

seed_iso() {
  # seed_iso <dir> <hostname> <ssh-public-key>：ESXi / Workstation 用的 NoCloud seed（VMware 侧）。
  local dir="$1" host="$2" key="$3" user
  user="$(guest_user)"
  # 传入的是公钥文件路径时读出内容；cloud-init 需要公钥本身。
  if [ -f "$key" ]; then key="$(head -n1 "$key")"; fi
  mkdir -p "$dir"
  cat >"$dir/user-data" <<YAML
#cloud-config
hostname: ${host}
manage_etc_hosts: true
users:
  - name: ${user}
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${key}
ssh_pwauth: false
package_update: false
growpart:
  mode: auto
  devices: ['/']
packages:
  - open-vm-tools
runcmd:
  - [ sh, -c, "systemctl enable --now vmtoolsd 2>/dev/null || systemctl enable --now open-vm-tools 2>/dev/null || true" ]
YAML
  cat >"$dir/meta-data" <<YAML
instance-id: ${host}
local-hostname: ${host}
YAML
  if command -v cloud-localds >/dev/null 2>&1 || [ "${DRY_RUN:-0}" = "1" ]; then
    run cloud-localds "$dir/seed.iso" "$dir/user-data" "$dir/meta-data"
  elif command -v genisoimage >/dev/null 2>&1; then
    run genisoimage -quiet -output "$dir/seed.iso" -volid cidata -joliet -rock "$dir/user-data" "$dir/meta-data"
  elif command -v mkisofs >/dev/null 2>&1; then
    run mkisofs -quiet -output "$dir/seed.iso" -volid cidata -joliet -rock "$dir/user-data" "$dir/meta-data"
  elif command -v xorriso >/dev/null 2>&1; then
    run xorriso -as mkisofs -quiet -output "$dir/seed.iso" -volid cidata -joliet -rock "$dir/user-data" "$dir/meta-data"
  else
    die "生成 cloud-init ISO 需要 cloud-localds、genisoimage、mkisofs 或 xorriso"
  fi
}

check_ssh_key() {
  # dry-run 不读公钥，CI 与无 SSH 环境也能验证参数流程。
  [ "${DRY_RUN:-0}" = "1" ] && return 0
  [ -n "${SSH_PUBLIC_KEY:-}" ] || die "请设置 SSH_PUBLIC_KEY（默认读取 ~/.ssh/id_ed25519.pub）"
  [ -s "$SSH_PUBLIC_KEY" ] || die "SSH 公钥不存在：$SSH_PUBLIC_KEY"
}
