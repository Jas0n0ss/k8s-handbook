#!/usr/bin/env bash
# 交互式向导：用 read 逐项确认部署变量（回车采用默认值），写入变量文件，再交给 deploy.sh 继续创建。
# 由 deploy.sh source；依赖 common.sh 的 log/warn/die 与 deploy.sh 里已解析好的变量。

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_HEAD=$'\033[1;34m'; C_ASK=$'\033[1;36m'; C_DEF=$'\033[0;32m'; C_HINT=$'\033[2m'
  C_WARN=$'\033[1;33m'; C_KEY=$'\033[1m'; C_OFF=$'\033[0m'
else
  C_HEAD=""; C_ASK=""; C_DEF=""; C_HINT=""; C_WARN=""; C_KEY=""; C_OFF=""
fi

section() { printf '\n%s== %s ==%s\n' "$C_HEAD" "$*" "$C_OFF" >&2; }
hint() { printf '%s  %s%s\n' "$C_HINT" "$*" "$C_OFF" >&2; }

# ask VAR "提示" [默认值]：回车采用默认值。
ask() {
  local _ak_var="$1" _ak_label="$2" _ak_def="${3:-}" _ak_ans
  if [ -n "$_ak_def" ]; then
    printf '%s?%s %s %s[%s]%s: ' "$C_ASK" "$C_OFF" "$_ak_label" "$C_DEF" "$_ak_def" "$C_OFF" >&2
  else
    printf '%s?%s %s: ' "$C_ASK" "$C_OFF" "$_ak_label" >&2
  fi
  IFS= read -r _ak_ans || die "输入中断"
  printf -v "$_ak_var" '%s' "${_ak_ans:-$_ak_def}"
}

# ask_secret VAR "提示" [默认值]：不回显；已有值时回车保留。
ask_secret() {
  local _as_var="$1" _as_label="$2" _as_def="${3:-}" _as_ans _as_shown=""
  [ -n "$_as_def" ] && _as_shown=" ${C_DEF}[已设置，回车保留]${C_OFF}"
  printf '%s?%s %s%s: ' "$C_ASK" "$C_OFF" "$_as_label" "$_as_shown" >&2
  IFS= read -rs _as_ans || die "输入中断"
  printf '\n' >&2
  printf -v "$_as_var" '%s' "${_as_ans:-$_as_def}"
}

# choose VAR "提示" 默认值 选项...：可输入序号或选项本身。
choose() {
  local _ch_var="$1" _ch_label="$2" _ch_def="$3" _ch_ans _ch_i=1 _ch_opt
  shift 3
  printf '%s?%s %s\n' "$C_ASK" "$C_OFF" "$_ch_label" >&2
  for _ch_opt in "$@"; do
    if [ "${_ch_opt%%|*}" = "$_ch_def" ]; then
      printf '    %s%d) %s%s  %s← 默认%s\n' "$C_KEY" "$_ch_i" "${_ch_opt%%|*}" "$C_OFF" "$C_DEF" "$C_OFF" >&2
    else
      printf '    %d) %s\n' "$_ch_i" "${_ch_opt%%|*}" >&2
    fi
    [ "$_ch_opt" != "${_ch_opt#*|}" ] && hint "     ${_ch_opt#*|}"
    _ch_i=$((_ch_i + 1))
  done
  while :; do
    ask _ch_ans "选择" "$_ch_def"
    if [[ "$_ch_ans" =~ ^[0-9]+$ ]] && [ "$_ch_ans" -ge 1 ] && [ "$_ch_ans" -le $# ]; then
      _ch_opt="${!_ch_ans}"; printf -v "$_ch_var" '%s' "${_ch_opt%%|*}"; return 0
    fi
    for _ch_opt in "$@"; do
      if [ "${_ch_opt%%|*}" = "$_ch_ans" ]; then printf -v "$_ch_var" '%s' "$_ch_ans"; return 0; fi
    done
    printf '%s  无效选项：%s%s\n' "$C_WARN" "$_ch_ans" "$C_OFF" >&2
  done
}

ask_int() {
  local _ai_var="$1" _ai_label="$2" _ai_def="$3" _ai_v
  while :; do
    ask _ai_v "$_ai_label" "$_ai_def"
    [[ "$_ai_v" =~ ^[1-9][0-9]*$ ]] && { printf -v "$_ai_var" '%s' "$_ai_v"; return 0; }
    printf '%s  请输入正整数%s\n' "$C_WARN" "$C_OFF" >&2
  done
}

ask_ip() {
  local _ap_var="$1" _ap_label="$2" _ap_def="$3" _ap_v
  while :; do
    ask _ap_v "$_ap_label" "$_ap_def"
    [[ "$_ap_v" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && { printf -v "$_ap_var" '%s' "$_ap_v"; return 0; }
    printf '%s  IPv4 格式不对：%s%s\n' "$C_WARN" "$_ap_v" "$C_OFF" >&2
  done
}

# 2c4g / 4C8G / 8c16g → VM_CPU / VM_MEMORY(MB)
apply_size() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  [[ "$s" =~ ^([0-9]+)c([0-9]+)g$ ]] || return 1
  VM_CPU="${BASH_REMATCH[1]}"
  VM_MEMORY=$((BASH_REMATCH[2] * 1024))
}

current_size() {
  if [ $((VM_MEMORY % 1024)) -eq 0 ]; then echo "${VM_CPU}c$((VM_MEMORY / 1024))g"; else echo "custom"; fi
}

detect_ssh_key() {
  local k
  for k in "$SSH_PUBLIC_KEY" "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_ecdsa.pub" "$HOME/.ssh/id_rsa.pub"; do
    [ -n "$k" ] && [ -s "$k" ] && { echo "$k"; return 0; }
  done
  return 1
}

ask_ssh_key() {
  local found ans
  if found="$(detect_ssh_key)"; then
    hint "已自动读取本地公钥：$found（$(awk '{print $1, $3}' "$found")）"
  else
    found=""
    printf '%s  本机没有找到 ~/.ssh/*.pub%s\n' "$C_WARN" "$C_OFF" >&2
  fi
  while :; do
    ask ans "SSH 公钥（路径，或直接粘贴 ssh-... 公钥；输入 gen 生成新密钥）" "$found"
    case "$ans" in
      ssh-*|ecdsa-*)
        mkdir -p "$ROOT/config"
        printf '%s\n' "$ans" >"$ROOT/config/lab_ssh_key.pub"
        SSH_PUBLIC_KEY="$ROOT/config/lab_ssh_key.pub"
        hint "已保存到 $SSH_PUBLIC_KEY"
        return 0 ;;
      gen)
        command -v ssh-keygen >/dev/null 2>&1 || { warn "缺少 ssh-keygen"; continue; }
        if [ ! -e "$HOME/.ssh/id_ed25519" ]; then
          mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
          ssh-keygen -t ed25519 -N "" -C "k8s-lab" -f "$HOME/.ssh/id_ed25519" >/dev/null
        fi
        SSH_PUBLIC_KEY="$HOME/.ssh/id_ed25519.pub"
        hint "使用 $SSH_PUBLIC_KEY"
        return 0 ;;
      "") printf '%s  cloud-init 系统必须有 SSH 公钥%s\n' "$C_WARN" "$C_OFF" >&2 ;;
      *)
        ans="${ans/#\~/$HOME}"
        if [ -s "$ans" ]; then SSH_PUBLIC_KEY="$ans"; return 0; fi
        printf '%s  文件不存在：%s%s\n' "$C_WARN" "$ans" "$C_OFF" >&2 ;;
    esac
  done
}

run_wizard() {
  [ -t 0 ] || die "交互模式需要终端；非交互请直接传参数，或去掉 --interactive"
  printf '%s在 PVE / ESXi / Workstation 上创建实验 VM：逐项确认，回车采用默认值%s\n' "$C_HEAD" "$C_OFF" >&2

  section "平台与系统"
  choose PLATFORM "虚拟化平台" "$PLATFORM" \
    "pve|Proxmox VE：在 PVE 宿主机 root 下运行" \
    "esxi|VMware ESXi：本机需要 govc、qemu-img" \
    "workstation|VMware Workstation / Fusion：本机需要 vmrun、qemu-img"
  choose GUEST "Guest 系统" "$GUEST" \
    "rocky|Rocky Linux 9（GenericCloud）" \
    "ubuntu|Ubuntu LTS（官方 cloud image）" \
    "openeuler|openEuler LTS（官方 qcow2 + virt-customize 装 cloud-init）" \
    "talos|Talos Linux（无 SSH，用 talosctl 管理）"
  case "$GUEST" in
    ubuntu) choose UBUNTU_RELEASE "Ubuntu 版本" "$UBUNTU_RELEASE" "24.04|Noble Numbat" "26.04|Resolute Raccoon" ;;
    openeuler)
      ask OPENEULER_VERSION "openEuler 版本" "$OPENEULER_VERSION"
      ask OPENEULER_MIRROR "openEuler 镜像站（国内可用 https://mirrors.huaweicloud.com/openeuler）" "$OPENEULER_MIRROR"
      command -v virt-customize >/dev/null 2>&1 || hint "本机没有 virt-customize：创建时会提示安装，或改用已带 cloud-init 的镜像（OPENEULER_IMAGE_URL + OPENEULER_CUSTOMIZE=0）" ;;
    talos) ask TALOS_VERSION "Talos 版本（与 talosctl 同 minor）" "${TALOS_VERSION:-v1.14.0}" ;;
  esac

  section "规格"
  ask_int VM_COUNT "VM 数量" "$VM_COUNT"
  ask VM_NAME "名称前缀（VM 为 前缀-1、前缀-2…）" "$VM_NAME"
  local size
  while :; do
    choose size "单台规格" "$(current_size)" "2c4g|2 vCPU / 4 GiB，k3s/kubeadm 起步" "4c8g|4 vCPU / 8 GiB，控制面 + 常用插件" "8c16g|8 vCPU / 16 GiB，可观测性 / 服务网格" "custom|自定义，如 6c12g"
    [ "$size" = "custom" ] && ask size "输入规格（NcMg）" "$(current_size | sed 's/custom/2c4g/')"
    apply_size "$size" && break
    printf '%s  格式应为 NcMg，例如 4c8g%s\n' "$C_WARN" "$C_OFF" >&2
  done
  ask VM_DISK "系统盘大小" "$VM_DISK"

  section "网络"
  if [ "$PLATFORM" = "pve" ] && [ "$GUEST" != "talos" ]; then
    choose IP_MODE "地址分配" "$IP_MODE" "dhcp|路由器分配，建议按 MAC 做保留" "static|cloud-init 写入静态地址"
  else
    IP_MODE=dhcp
    hint "当前组合使用 DHCP，请在路由器按 MAC 做保留"
  fi
  if [ "$IP_MODE" = "static" ]; then
    ask_ip IP_BASE "第 1 台的地址（后续依次 +1）" "$IP_BASE"
    ask_int IP_CIDR "掩码位数" "$IP_CIDR"
    ask_ip IP_GATEWAY "网关" "$IP_GATEWAY"
    ask_ip IP_DNS "DNS" "${IP_DNS:-$IP_GATEWAY}"
  fi

  case "$PLATFORM" in
    pve)
      section "Proxmox VE"
      ask PVE_STORAGE "存储（磁盘 + cloud-init 盘）" "${PVE_STORAGE:-local-lvm}"
      ask PVE_BRIDGE "网桥" "${PVE_BRIDGE:-vmbr0}"
      ask_int VMID_BASE "VMID 起始值（第 1 台为 +1）" "$VMID_BASE" ;;
    esxi)
      section "VMware ESXi"
      ask ESXI_URL "ESXi 地址" "${ESXI_URL:-https://192.168.2.5}"
      ask ESXI_USER "用户名" "${ESXI_USER:-root}"
      ask_secret ESXI_PASSWORD "密码" "${ESXI_PASSWORD:-}"
      ask ESXI_DATASTORE "Datastore" "${ESXI_DATASTORE:-datastore1}"
      ask ESXI_NETWORK "端口组" "${ESXI_NETWORK:-VM Network}" ;;
    workstation)
      section "VMware Workstation"
      ask WORKSTATION_DIR "VM 存放目录" "${WORKSTATION_DIR:-$HOME/vmware/k8s-lab}" ;;
  esac

  if [ "$GUEST" != "talos" ]; then
    section "登录"
    ask_ssh_key
    local def_user
    def_user="$(LAB_USER='' guest_user)"
    ask LAB_USER "登录用户" "${LAB_USER:-$def_user}"
    # 与系统默认相同就不写进变量文件，换系统时自动跟随。
    [ "$LAB_USER" = "$def_user" ] && LAB_USER=""
  fi
}

save_config() {
  local file="$1" v
  mkdir -p "$(dirname "$file")"
  [ -f "$file" ] && cp "$file" "$file.bak"
  {
    printf '# 由 deploy.sh --interactive 生成于 %s；可直接编辑，下次运行作为默认值。\n' "$(date '+%F %T')"
    for v in PLATFORM GUEST VM_COUNT VM_NAME VM_CPU VM_MEMORY VM_DISK \
      IP_MODE IP_BASE IP_CIDR IP_GATEWAY IP_DNS SSH_PUBLIC_KEY LAB_USER VMID_BASE \
      UBUNTU_RELEASE OPENEULER_VERSION OPENEULER_MIRROR OPENEULER_CUSTOMIZE TALOS_VERSION TALOS_CP_COUNT \
      PVE_STORAGE PVE_BRIDGE ESXI_URL ESXI_USER ESXI_PASSWORD ESXI_DATASTORE ESXI_NETWORK WORKSTATION_DIR; do
      [ -n "${!v:-}" ] && printf '%s=%q\n' "$v" "${!v}"
    done
  } >"$file"
  chmod 600 "$file"
  log "已写入变量文件：$file"
}

show_summary() {
  local row
  section "确认"
  for row in \
    "平台|$PLATFORM" "系统|$GUEST$( [ "$GUEST" = ubuntu ] && echo " $UBUNTU_RELEASE")$( [ "$GUEST" = openeuler ] && echo " $OPENEULER_VERSION")" \
    "数量|$VM_COUNT（${VM_NAME}-1 … ${VM_NAME}-${VM_COUNT}）" "规格|${VM_CPU} vCPU / $((VM_MEMORY / 1024)) GiB / $VM_DISK" \
    "网络|$IP_MODE$( [ "$IP_MODE" = static ] && echo " 从 $IP_BASE/$IP_CIDR 起，网关 $IP_GATEWAY")"; do
    printf '  %s%-6s%s %s\n' "$C_KEY" "${row%%|*}" "$C_OFF" "${row#*|}" >&2
  done
  [ "$GUEST" != "talos" ] && printf '  %s%-6s%s 用户 %s，公钥 %s\n' "$C_KEY" "登录" "$C_OFF" "$(guest_user)" "$SSH_PUBLIC_KEY" >&2
  return 0
}

confirm() {
  local ans
  printf '%s?%s %s %s[Y/n]%s: ' "$C_ASK" "$C_OFF" "$1" "$C_DEF" "$C_OFF" >&2
  IFS= read -r ans || return 1
  case "$ans" in y|Y|yes|YES|"") return 0 ;; *) return 1 ;; esac
}
