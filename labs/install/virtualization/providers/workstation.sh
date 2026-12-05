#!/usr/bin/env bash
# VMware Workstation：qcow2 转 vmdk，手写 .vmx，vmrun 启动。
# 支持 Linux/macOS/Windows 的 vmrun；Windows 请在 WSL/Git Bash 里执行。

WORKSTATION_DIR="${WORKSTATION_DIR:-$HOME/vmware/k8s-lab}"
VMRUN="${VMRUN:-}"

find_vmrun() {
  if [ -n "$VMRUN" ] && [ -x "$VMRUN" ]; then return 0; fi
  if command -v vmrun >/dev/null 2>&1; then VMRUN="$(command -v vmrun)"; return 0; fi
  for p in \
    "/Applications/VMware Fusion.app/Contents/Public/vmrun" \
    "/usr/bin/vmrun" \
    "/usr/local/bin/vmrun" \
    "/mnt/c/Program Files (x86)/VMware/VMware Workstation/vmrun.exe" \
    "/mnt/c/Program Files/VMware/VMware Workstation/vmrun.exe"; do
    if [ -x "$p" ] || [ -f "$p" ]; then VMRUN="$p"; return 0; fi
  done
  return 1
}

prepare_image() {
  run mkdir -p "$WORKSTATION_DIR/images"
  require_cmd qemu-img
  if [ "$GUEST" = "talos" ]; then
    if [ -z "$TALOS_IMAGE_URL" ]; then
      TALOS_IMAGE_URL="https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}/metal-amd64.raw.xz"
    fi
    local xz="$WORKSTATION_DIR/images/talos-metal-amd64.raw.xz"
    local raw="$WORKSTATION_DIR/images/talos-metal-amd64.raw"
    download "$TALOS_IMAGE_URL" "$xz"
    if [ ! -s "$raw" ]; then
      require_cmd xz
      run xz -dkf "$xz"
    fi
    DISK_VMDK="$WORKSTATION_DIR/images/talos-metal-amd64.vmdk"
    if [ ! -s "$DISK_VMDK" ]; then
      run qemu-img convert -f raw -O vmdk -o subformat=monolithicSparse "$raw" "$DISK_VMDK"
    fi
  else
    prepare_guest_qcow "$WORKSTATION_DIR/images"
    local name
    name="$(basename "$QCOW_IMAGE" .qcow2)"
    DISK_VMDK="$WORKSTATION_DIR/images/${name}.vmdk"
    if [ ! -s "$DISK_VMDK" ]; then
      run qemu-img convert -f qcow2 -O vmdk -o subformat=monolithicSparse "$QCOW_IMAGE" "$DISK_VMDK"
    fi
  fi
}

write_vmx() {
  local dir="$1" name="$2" seed="$3" vmx="$1/$2.vmx"
  local guestos
  guestos="$(guest_vmx_guestos)"
  cat >"$vmx" <<VMX
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "20"
displayName = "${name}"
guestOS = "${guestos}"
firmware = "efi"
memsize = "${VM_MEMORY}"
numvcpus = "${VM_CPU}"
scsi0.present = "TRUE"
scsi0.virtualDev = "pvscsi"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "disk.vmdk"
ethernet0.present = "TRUE"
ethernet0.connectionType = "bridged"
ethernet0.virtualDev = "vmxnet3"
ethernet0.addressType = "generated"
VMX
  if [ -n "$seed" ]; then
    cat >>"$vmx" <<VMX
ide1:0.present = "TRUE"
ide1:0.fileName = "seed.iso"
ide1:0.deviceType = "cdrom-image"
VMX
  fi
}

provision() {
  [ "$DRY_RUN" = "1" ] || find_vmrun || die "找不到 vmrun；请设置 VMRUN 指向 VMware Workstation/Fusion 的 vmrun"
  require_cmd qemu-img
  [ "$IP_MODE" = "dhcp" ] || warn "Workstation 使用 DHCP；静态地址请在路由器做 DHCP 保留。"

  prepare_image
  local i name dir seed
  for i in $(seq 1 "$VM_COUNT"); do
    name="${VM_NAME}-${i}"
    dir="$WORKSTATION_DIR/$name"
    seed=""
    log "创建 $name → $dir"
    mkdir -p "$dir"
    run cp "$DISK_VMDK" "$dir/disk.vmdk"

    if [ "$GUEST" != "talos" ]; then
      check_ssh_key
      seed_iso "$dir" "$name" "$SSH_PUBLIC_KEY" "$GUEST_USER"
      seed="yes"
    fi
    write_vmx "$dir" "$name" "$seed"

    if [ "$DRY_RUN" = "1" ]; then
      printf '+ %q -T ws start %q nogui\n' "$VMRUN" "$dir/$name.vmx"
    else
      "$VMRUN" -T ws start "$dir/$name.vmx" nogui
      if [ "$GUEST" = "talos" ]; then
        warn "Talos 没有 VMware Tools；请在 DHCP 租约或 Workstation 控制台查 IP。"
      else
        "$VMRUN" -T ws getGuestIPAddress "$dir/$name.vmx" -wait 2>/dev/null || warn "$name 暂无 VMware Tools IP；请在 DHCP 租约里查 MAC。"
      fi
    fi
  done

  cat <<EOF2

下一步：
  $(if [ "$GUEST" = "talos" ]; then echo "Talos: 用 talosctl apply-config；Workstation 里用 VM → Power → 打开控制台查看维护模式 IP"; else echo "登录：ssh ${GUEST_USER}@<IP>；装 k3s 用 bootstrap/node-k3s.sh"; fi)
  Workstation 的 DHCP 租约在虚拟网络编辑器 / 路由器里查 MAC。

EOF2
}
