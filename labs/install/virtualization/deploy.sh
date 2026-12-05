#!/usr/bin/env bash
# 统一入口：在 PVE / ESXi / VMware Workstation 上创建 Rocky、Ubuntu、openEuler 或 Talos 实验 VM。
# 不带参数直接运行会进入交互式问答；带参数时按参数执行，适合写进脚本。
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
GUEST_USER="${GUEST_USER:-}"
DRY_RUN="${DRY_RUN:-0}"
VMID_BASE="${VMID_BASE:-900}"
IMAGE_DIR="${IMAGE_DIR:-$ROOT/images}"
ROCKY_IMAGE_URL="${ROCKY_IMAGE_URL:-https://download.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2}"
UBUNTU_IMAGE_URL="${UBUNTU_IMAGE_URL:-https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img}"
OPENEULER_IMAGE_URL="${OPENEULER_IMAGE_URL:-https://repo.openeuler.org/openEuler-24.03-LTS/virtual_machine_img/x86_64/openEuler-24.03-LTS-x86_64.qcow2.xz}"
TALOS_VERSION="${TALOS_VERSION:-}"
TALOS_IMAGE_URL="${TALOS_IMAGE_URL:-}"
TALOS_CP_COUNT="${TALOS_CP_COUNT:-3}"
INTERACTIVE=0
NO_ARGS=$# # 记录原始参数个数，决定是否自动进入交互模式

usage() {
  cat <<'USAGE'
用法：
  ./deploy.sh --platform pve|esxi|workstation --guest rocky|ubuntu|openeuler|talos [选项]
  ./deploy.sh --interactive

常用选项：
  --platform P       pve / esxi / workstation
  --guest G          rocky / ubuntu / openeuler / talos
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
  --interactive, -i  交互式问答，逐项确认参数
  --dry-run          只打印命令，不实际创建
  -h, --help         显示帮助

平台变量（也可写进 config/lab.env）：
  PVE：PVE_STORAGE=local-lvm  PVE_BRIDGE=vmbr0
  ESXi：ESXI_URL / ESXI_USER / ESXI_PASSWORD / ESXI_DATASTORE / ESXI_NETWORK
  Workstation：WORKSTATION_DIR / VMRUN
  镜像：ROCKY_IMAGE_URL / UBUNTU_IMAGE_URL / OPENEULER_IMAGE_URL
  Talos：TALOS_VERSION=v1.14.0（必填）或 TALOS_IMAGE_URL

guest 与默认登录用户：
  rocky → rocky，ubuntu → ubuntu，openeuler → openeuler，talos 无 SSH。
  需要换用户时设 GUEST_USER，cloud-init 会按这个用户名创建账号。
USAGE
}

ask() {
  # ask <变量名> <提示> [默认值]
  local var="$1" prompt="$2" def="${3-}" ans
  if [ -n "$def" ]; then
    read -r -p "  ${prompt} [${def}]: " ans || exit 1
    ans="${ans:-$def}"
  else
    read -r -p "  ${prompt}: " ans || exit 1
  fi
  printf -v "$var" '%s' "$ans"
}

ask_secret() {
  local var="$1" prompt="$2" ans
  read -r -s -p "  ${prompt}: " ans || exit 1
  echo
  printf -v "$var" '%s' "$ans"
}

ask_number() {
  local var="$1" prompt="$2" def="${3-}" val
  while :; do
    ask "$var" "$prompt" "$def"
    val="${!var}"
    case "$val" in
      ''|*[!0-9]*) warn "请输入大于 0 的整数：$val" ;;
      *) return 0 ;;
    esac
  done
}

ask_choice() {
  # ask_choice <变量名> <提示> <默认值> <候选...>
  local var="$1" prompt="$2" def="$3"; shift 3
  local allowed=" $* " val
  while :; do
    ask "$var" "${prompt}（$*）" "$def"
    val="${!var}"
    case "$allowed" in *" ${val} "*) return 0 ;; esac
    warn "取值必须是：$*"
  done
}

ask_yes_no() {
  local var="$1" prompt="$2" def="${3:-n}" ans
  while :; do
    ask "$var" "${prompt}（y/n）" "$def"
    case "${!var}" in
      y|Y|yes|YES) printf -v "$var" '%s' 1; return 0 ;;
      n|N|no|NO)   printf -v "$var" '%s' 0; return 0 ;;
      *) warn "请输入 y 或 n" ;;
    esac
  done
}

interactive_setup() {
  [ -t 0 ] || die "交互模式需要终端输入；请改用命令行参数（--help 查看）"
  log "交互式创建实验 VM，直接回车使用中括号里的默认值"
  ask_choice PLATFORM "平台" "$PLATFORM" pve esxi workstation
  ask_choice GUEST "guest 系统" "$GUEST" rocky ubuntu openeuler talos
  ask_number VM_COUNT "VM 数量" "$VM_COUNT"
  ask VM_NAME "名称前缀" "$VM_NAME"
  ask_number VM_CPU "每台 vCPU" "$VM_CPU"
  ask_number VM_MEMORY "每台内存 MB" "$VM_MEMORY"
  ask VM_DISK "每台磁盘，例如 20G" "$VM_DISK"
  ask_choice IP_MODE "地址模式" "$IP_MODE" dhcp static
  if [ "$IP_MODE" = "static" ]; then
    ask IP_BASE "静态 IP 起始地址" "$IP_BASE"
    ask IP_GATEWAY "网关" "$IP_GATEWAY"
    ask_number IP_CIDR "子网掩码位数" "$IP_CIDR"
    ask IP_DNS "DNS" "$IP_DNS"
  fi

  if [ "$GUEST" = "talos" ]; then
    ask TALOS_VERSION "Talos 版本（与 talosctl 同一 minor）" "${TALOS_VERSION:-v1.14.0}"
  else
    ask SSH_PUBLIC_KEY "SSH 公钥路径" "$SSH_PUBLIC_KEY"
    ask GUEST_USER "登录用户（留空用默认）" "$GUEST_USER"
  fi

  case "$PLATFORM" in
    pve)
      ask VMID_BASE "VMID 起始值" "$VMID_BASE"
      ask PVE_STORAGE "PVE 存储" "${PVE_STORAGE:-local-lvm}"
      ask PVE_BRIDGE "PVE 网桥" "${PVE_BRIDGE:-vmbr0}"
      ;;
    esxi)
      ask ESXI_URL "ESXi 地址" "${ESXI_URL:-https://192.168.2.5}"
      ask ESXI_USER "ESXi 用户" "${ESXI_USER:-root}"
      local keep_password="${ESXI_PASSWORD:-}"
      ask_secret ESXI_PASSWORD "ESXi 密码（直接回车沿用已设置的值）"
      [ -n "$ESXI_PASSWORD" ] || ESXI_PASSWORD="$keep_password"
      ask ESXI_DATASTORE "数据存储" "${ESXI_DATASTORE:-datastore1}"
      ask ESXI_NETWORK "端口组" "${ESXI_NETWORK:-VM Network}"
      ;;
    workstation)
      ask WORKSTATION_DIR "VM 存放目录" "${WORKSTATION_DIR:-$HOME/vmware/k8s-lab}"
      ;;
  esac

  ask_yes_no DRY_RUN "只打印命令，不实际创建" "$([ "$DRY_RUN" = "1" ] && echo y || echo n)"
  cat <<EOF

  即将执行：
    平台      $PLATFORM
    系统      $GUEST${GUEST_USER:+（用户 ${GUEST_USER}）}
    数量      $VM_COUNT
    名称      $VM_NAME-1 … $VM_NAME-$VM_COUNT
    规格      ${VM_CPU} vCPU / ${VM_MEMORY} MB / ${VM_DISK}
    地址      $IP_MODE$( [ "$IP_MODE" = "static" ] && echo "，起始 $IP_BASE/${IP_CIDR}，网关 $IP_GATEWAY" )
$( [ "$DRY_RUN" = "1" ] && echo "    模式      dry-run，只打印命令" )
EOF
  ask_yes_no CONFIRM "继续" "y" || true
  [ "${CONFIRM:-1}" = "1" ] || { log "已取消"; exit 0; }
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
    --interactive|-i) INTERACTIVE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done

if [ "$INTERACTIVE" = "1" ] || { [ "$NO_ARGS" -eq 0 ] && [ -t 0 ]; }; then
  interactive_setup
fi

case "$PLATFORM" in pve|esxi|workstation) ;; *) die "platform 必须是 pve、esxi 或 workstation" ;; esac
case "$GUEST" in rocky|ubuntu|openeuler|talos) ;; *) die "guest 必须是 rocky、ubuntu、openeuler 或 talos" ;; esac
case "$IP_MODE" in dhcp|static) ;; *) die "ip-mode 必须是 dhcp 或 static" ;; esac
case "$VM_COUNT" in ''|*[!0-9]*) die "count 必须是整数" ;; esac
[ "$VM_COUNT" -ge 1 ] || die "count 必须 >= 1"
if [ "$GUEST" = "talos" ] && [ -z "$TALOS_VERSION" ] && [ -z "$TALOS_IMAGE_URL" ]; then
  die "Talos 需要 TALOS_VERSION 或 TALOS_IMAGE_URL"
fi
if [ "$GUEST" != "talos" ] && [ "$IP_MODE" = "static" ] && [ "$PLATFORM" != "pve" ]; then
  warn "$PLATFORM 不支持脚本写静态地址，将按 DHCP 启动；请在路由器做地址保留。"
  IP_MODE="dhcp"
fi
if [ -z "$GUEST_USER" ] && [ "$GUEST" != "talos" ]; then
  GUEST_USER="$(default_guest_user)"
fi

export PLATFORM GUEST VM_COUNT VM_NAME VM_CPU VM_MEMORY VM_DISK IP_MODE IP_BASE IP_CIDR IP_GATEWAY IP_DNS
export SSH_PUBLIC_KEY GUEST_USER DRY_RUN VMID_BASE IMAGE_DIR
export ROCKY_IMAGE_URL UBUNTU_IMAGE_URL OPENEULER_IMAGE_URL TALOS_VERSION TALOS_IMAGE_URL TALOS_CP_COUNT

log "平台=$PLATFORM 系统=$GUEST 数量=$VM_COUNT 名称=$VM_NAME${GUEST_USER:+ 用户=$GUEST_USER}"
# shellcheck source=providers/${PLATFORM}.sh
source "$ROOT/providers/${PLATFORM}.sh"
provision
