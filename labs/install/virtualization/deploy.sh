#!/usr/bin/env bash
# 统一入口：在 PVE / ESXi / VMware Workstation 上创建 Rocky 或 Talos 实验 VM。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$ROOT/config/lab.env" ]; then
  # shellcheck disable=SC1091
  set -a; source "$ROOT/config/lab.env"; set +a
fi
# shellcheck source=lib/common.sh
source "$ROOT/lib/common.sh"

PLATFORM="${PLATFORM:-pve}"
GUEST="${GUEST:-rocky}"
VM_COUNT="${VM_COUNT:-3}"
VM_NAME="${VM_NAME:-lab}"
VM_CPU="${VM_CPU:-2}"
VM_MEMORY="${VM_MEMORY:-4096}"
VM_DISK="${VM_DISK:-20G}"
IP_MODE="${IP_MODE:-dhcp}"
IP_BASE="${IP_BASE:-192.168.2.10}"
IP_CIDR="${IP_CIDR:-24}"
IP_GATEWAY="${IP_GATEWAY:-192.168.2.1}"
IP_DNS="${IP_DNS:-192.168.2.1}"
SSH_PUBLIC_KEY="${SSH_PUBLIC_KEY:-$HOME/.ssh/id_ed25519.pub}"
DRY_RUN="${DRY_RUN:-0}"
VMID_BASE="${VMID_BASE:-900}"
IMAGE_DIR="${IMAGE_DIR:-$ROOT/images}"
ROCKY_IMAGE_URL="${ROCKY_IMAGE_URL:-https://download.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2}"
TALOS_VERSION="${TALOS_VERSION:-}"
TALOS_IMAGE_URL="${TALOS_IMAGE_URL:-}"
TALOS_CP_COUNT="${TALOS_CP_COUNT:-3}"

usage() {
  cat <<'USAGE'
用法：
  ./deploy.sh --platform pve|esxi|workstation --guest rocky|talos [选项]

常用选项：
  --platform P       pve / esxi / workstation
  --guest G          rocky / talos
  --count N          VM 数量（默认 3）
  --name NAME        VM 名称前缀（默认 lab）
  --cpu N            每台 vCPU（默认 2）
  --memory MB        每台内存（默认 4096）
  --disk SIZE        磁盘（默认 20G）
  --ip-mode MODE     dhcp / static（默认 dhcp；PVE 支持 static）
  --ip-base IP       静态 IP 起始地址（默认 192.168.2.10）
  --gateway IP       网关
  --cidr N           子网掩码位数（默认 24）
  --ssh-key PATH     SSH 公钥
  --dry-run          只打印命令，不实际创建
  -h, --help         显示帮助

平台变量（也可写进 config/lab.env）：
  PVE：PVE_STORAGE=local-lvm  PVE_BRIDGE=vmbr0
  ESXi：ESXI_URL / ESXI_USER / ESXI_PASSWORD / ESXI_DATASTORE / ESXI_NETWORK
  Workstation：WORKSTATION_DIR / VMRUN
  Talos：TALOS_VERSION=v1.9.5（必填）或 TALOS_IMAGE_URL
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLATFORM="$2"; shift 2 ;;
    --guest) GUEST="$2"; shift 2 ;;
    --count) VM_COUNT="$2"; shift 2 ;;
    --name) VM_NAME="$2"; shift 2 ;;
    --cpu) VM_CPU="$2"; shift 2 ;;
    --memory) VM_MEMORY="$2"; shift 2 ;;
    --disk) VM_DISK="$2"; shift 2 ;;
    --ip-mode) IP_MODE="$2"; shift 2 ;;
    --ip-base) IP_BASE="$2"; shift 2 ;;
    --gateway) IP_GATEWAY="$2"; shift 2 ;;
    --cidr) IP_CIDR="$2"; shift 2 ;;
    --ssh-key) SSH_PUBLIC_KEY="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done

case "$PLATFORM" in pve|esxi|workstation) ;; *) die "platform 必须是 pve、esxi 或 workstation" ;; esac
case "$GUEST" in rocky|talos) ;; *) die "guest 必须是 rocky 或 talos" ;; esac
case "$IP_MODE" in dhcp|static) ;; *) die "ip-mode 必须是 dhcp 或 static" ;; esac
[ "$VM_COUNT" -ge 1 ] || die "count 必须 >= 1"
if [ "$GUEST" = "talos" ] && [ -z "$TALOS_VERSION" ] && [ -z "$TALOS_IMAGE_URL" ]; then
  die "Talos 需要 TALOS_VERSION 或 TALOS_IMAGE_URL"
fi

export PLATFORM GUEST VM_COUNT VM_NAME VM_CPU VM_MEMORY VM_DISK IP_MODE IP_BASE IP_CIDR IP_GATEWAY IP_DNS
export SSH_PUBLIC_KEY DRY_RUN VMID_BASE IMAGE_DIR ROCKY_IMAGE_URL TALOS_VERSION TALOS_IMAGE_URL TALOS_CP_COUNT

log "平台=$PLATFORM 系统=$GUEST 数量=$VM_COUNT 名称=$VM_NAME"
# shellcheck source=providers/${PLATFORM}.sh
source "$ROOT/providers/${PLATFORM}.sh"
provision
