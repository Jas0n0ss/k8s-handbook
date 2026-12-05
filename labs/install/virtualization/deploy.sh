#!/usr/bin/env bash
# 统一入口：在 PVE / ESXi / VMware Workstation 上创建 Rocky / Ubuntu / openEuler / Talos 实验 VM。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$ROOT/lib/common.sh"

# 先找 --config，变量文件里的值作为默认值，命令行参数再覆盖。
CONFIG_FILE="${CONFIG_FILE:-$ROOT/config/lab.env}"
# 只带 --config / --dry-run / -y 时仍视为“没给部署参数”，终端里会进入向导。
DEPLOY_ARGS=0
prev=""
for a in "$@"; do
  if [ "$prev" = "--config" ]; then CONFIG_FILE="$a"; prev=""; continue; fi
  case "$a" in --config|--dry-run|-y|--yes) ;; *) DEPLOY_ARGS=1 ;; esac
  prev="$a"
done
if [ -f "$CONFIG_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
  set +a
fi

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
UBUNTU_RELEASE="${UBUNTU_RELEASE:-24.04}"
UBUNTU_IMAGE_URL="${UBUNTU_IMAGE_URL:-}"
OPENEULER_VERSION="${OPENEULER_VERSION:-24.03-LTS-SP4}"
OPENEULER_MIRROR="${OPENEULER_MIRROR:-https://repo.openeuler.org}"
OPENEULER_IMAGE_URL="${OPENEULER_IMAGE_URL:-}"
OPENEULER_CUSTOMIZE="${OPENEULER_CUSTOMIZE:-1}"
LAB_USER="${LAB_USER:-}"
TALOS_VERSION="${TALOS_VERSION:-}"
TALOS_IMAGE_URL="${TALOS_IMAGE_URL:-}"
TALOS_CP_COUNT="${TALOS_CP_COUNT:-3}"
INTERACTIVE=0
ASSUME_YES=0
RELEASE=""
SIZE=""

usage() {
  cat <<'USAGE'
用法：
  ./deploy.sh                      终端里不带参数：进入交互向导，逐项确认后写入 config/lab.env 并创建
  ./deploy.sh -i [选项]            带参数也进向导，参数作为默认值
  ./deploy.sh --platform pve|esxi|workstation --guest rocky|ubuntu|openeuler|talos [选项]

交互与配置：
  -i, --interactive  交互向导（彩色提示，回车采用默认值）
  -y, --yes          跳过创建前确认
  --config FILE      变量文件（默认 config/lab.env；向导结果也写到这里）

常用选项：
  --platform P       pve / esxi / workstation
  --guest G          rocky / ubuntu / openeuler / talos
  --count N          VM 数量（默认 3）
  --name NAME        VM 名称前缀（默认 lab）
  --size NcMg        规格简写，如 2c4g（默认）/ 4c8g / 8c16g
  --cpu N            每台 vCPU（默认 2）
  --memory MB        每台内存（默认 4096）
  --disk SIZE        磁盘（默认 20G）
  --ip-mode MODE     dhcp / static（默认 dhcp；PVE 支持 static）
  --ip-base IP       静态 IP 起始地址（默认 192.168.2.10）
  --gateway IP       网关
  --cidr N           子网掩码位数（默认 24）
  --release VER      系统版本：Ubuntu 24.04|26.04，openEuler 24.03-LTS-SP4，Talos v1.14.0
  --ssh-key PATH     SSH 公钥（Rocky / Ubuntu / openEuler 由 cloud-init 注入）
  --user NAME        登录用户（默认 rocky / ubuntu / openeuler）
  --dry-run          只打印命令，不实际创建
  -h, --help         显示帮助

平台变量（也可写进 config/lab.env）：
  PVE：PVE_STORAGE=local-lvm  PVE_BRIDGE=vmbr0
  ESXi：ESXI_URL / ESXI_USER / ESXI_PASSWORD / ESXI_DATASTORE / ESXI_NETWORK
  Workstation：WORKSTATION_DIR / VMRUN
  Ubuntu：UBUNTU_RELEASE=24.04（可选 26.04）或 UBUNTU_IMAGE_URL
  openEuler：OPENEULER_VERSION=24.03-LTS-SP4  OPENEULER_MIRROR  OPENEULER_IMAGE_URL
             （需要 virt-customize 预装 cloud-init；镜像已带时 OPENEULER_CUSTOMIZE=0）
  登录用户：默认 rocky / ubuntu / openeuler，可用 LAB_USER 覆盖
  Talos：TALOS_VERSION=v1.14.0（必填）或 TALOS_IMAGE_URL
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLATFORM="$2"; shift 2 ;;
    --guest) GUEST="$2"; shift 2 ;;
    --count) VM_COUNT="$2"; shift 2 ;;
    --name) VM_NAME="$2"; shift 2 ;;
    --size) SIZE="$2"; shift 2 ;;
    --cpu) VM_CPU="$2"; shift 2 ;;
    --memory) VM_MEMORY="$2"; shift 2 ;;
    --disk) VM_DISK="$2"; shift 2 ;;
    --ip-mode) IP_MODE="$2"; shift 2 ;;
    --ip-base) IP_BASE="$2"; shift 2 ;;
    --gateway) IP_GATEWAY="$2"; shift 2 ;;
    --cidr) IP_CIDR="$2"; shift 2 ;;
    --ssh-key) SSH_PUBLIC_KEY="$2"; shift 2 ;;
    --user) LAB_USER="$2"; shift 2 ;;
    --release) RELEASE="$2"; shift 2 ;;
    --config) shift 2 ;;
    -i|--interactive) INTERACTIVE=1; shift ;;
    -y|--yes) ASSUME_YES=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done

# shellcheck source=lib/wizard.sh
source "$ROOT/lib/wizard.sh"
if [ -n "$SIZE" ]; then apply_size "$SIZE" || die "--size 格式应为 NcMg，例如 4c8g"; fi
if [ -n "$RELEASE" ]; then
  case "$GUEST" in
    ubuntu) UBUNTU_RELEASE="$RELEASE" ;;
    openeuler) OPENEULER_VERSION="$RELEASE" ;;
    talos) TALOS_VERSION="$RELEASE" ;;
    *) warn "--release 对 $GUEST 无效，已忽略" ;;
  esac
fi

# 没有部署参数且在终端里运行时，默认进入向导。
if [ "$DEPLOY_ARGS" -eq 0 ] && [ -t 0 ] && [ -t 1 ]; then INTERACTIVE=1; fi
if [ "$INTERACTIVE" = "1" ]; then
  run_wizard
  save_config "$CONFIG_FILE"
  show_summary
  if [ "$ASSUME_YES" != "1" ] && [ "$DRY_RUN" != "1" ]; then
    confirm "现在创建 $VM_COUNT 台 VM？" || { log "已保存配置，未创建。之后可运行：./deploy.sh --config $CONFIG_FILE -y"; exit 0; }
  fi
fi

UBUNTU_IMAGE_URL="${UBUNTU_IMAGE_URL:-https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release/ubuntu-${UBUNTU_RELEASE}-server-cloudimg-amd64.img}"
OPENEULER_IMAGE_URL="${OPENEULER_IMAGE_URL:-${OPENEULER_MIRROR}/openEuler-${OPENEULER_VERSION}/virtual_machine_img/x86_64/openEuler-${OPENEULER_VERSION}-x86_64.qcow2.xz}"

case "$PLATFORM" in pve|esxi|workstation) ;; *) die "platform 必须是 pve、esxi 或 workstation" ;; esac
case "$GUEST" in rocky|ubuntu|openeuler|talos) ;; *) die "guest 必须是 rocky、ubuntu、openeuler 或 talos" ;; esac
case "$IP_MODE" in dhcp|static) ;; *) die "ip-mode 必须是 dhcp 或 static" ;; esac
[ "$VM_COUNT" -ge 1 ] || die "count 必须 >= 1"
if [ "$GUEST" = "talos" ] && [ -z "$TALOS_VERSION" ] && [ -z "$TALOS_IMAGE_URL" ]; then
  die "Talos 需要 TALOS_VERSION 或 TALOS_IMAGE_URL"
fi

export PLATFORM GUEST VM_COUNT VM_NAME VM_CPU VM_MEMORY VM_DISK IP_MODE IP_BASE IP_CIDR IP_GATEWAY IP_DNS
export SSH_PUBLIC_KEY DRY_RUN VMID_BASE IMAGE_DIR ROCKY_IMAGE_URL TALOS_VERSION TALOS_IMAGE_URL TALOS_CP_COUNT
export UBUNTU_RELEASE UBUNTU_IMAGE_URL OPENEULER_VERSION OPENEULER_MIRROR OPENEULER_IMAGE_URL OPENEULER_CUSTOMIZE LAB_USER

log "平台=$PLATFORM 系统=$GUEST 数量=$VM_COUNT 名称=$VM_NAME"
# shellcheck source=providers/${PLATFORM}.sh
source "$ROOT/providers/${PLATFORM}.sh"
provision
