#!/usr/bin/env bash
# VMware ESXi：govc 创建 VM，Rocky / Ubuntu / openEuler 用 cloud-init seed ISO，Talos 用 raw 转 vmdk。

ESXI_DATASTORE="${ESXI_DATASTORE:-datastore1}"
ESXI_NETWORK="${ESXI_NETWORK:-VM Network}"
ESXI_RESOURCE_POOL="${ESXI_RESOURCE_POOL:-/Resources}"
# openEuler 官方 x86_64 qcow2 按 BIOS 引导处理，其余默认 EFI；可用 ESXI_FIRMWARE 覆盖。
if [ "$GUEST" = "openeuler" ]; then ESXI_FIRMWARE="${ESXI_FIRMWARE:-bios}"; else ESXI_FIRMWARE="${ESXI_FIRMWARE:-efi}"; fi
case "$GUEST" in
  ubuntu) ESXI_GUEST_ID="${ESXI_GUEST_ID:-ubuntu64Guest}" ;;
  openeuler) ESXI_GUEST_ID="${ESXI_GUEST_ID:-other5xLinux64Guest}" ;;
  talos) ESXI_GUEST_ID="${ESXI_GUEST_ID:-other5xLinux64Guest}" ;;
  *) ESXI_GUEST_ID="${ESXI_GUEST_ID:-rhel9_64Guest}" ;;
esac
ESXI_IMAGE_DIR="${ESXI_IMAGE_DIR:-$IMAGE_DIR/esxi}"

prepare_image() {
  mkdir -p "$ESXI_IMAGE_DIR"
  require_cmd qemu-img
  if [ "$GUEST" != "talos" ]; then
    cloud_image "$ESXI_IMAGE_DIR" open-vm-tools
    local sized="${CLOUD_IMAGE%.qcow2}-${VM_DISK}.qcow2"
    resized_copy "$CLOUD_IMAGE" "$sized"
    DISK_VMDK="${sized%.qcow2}.vmdk"
    [ -s "$DISK_VMDK" ] || run qemu-img convert -f qcow2 -O vmdk -o subformat=streamOptimized "$sized" "$DISK_VMDK"
  else
    if [ -z "$TALOS_IMAGE_URL" ]; then
      TALOS_IMAGE_URL="https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}/metal-amd64.raw.xz"
    fi
    local xz="$ESXI_IMAGE_DIR/talos-metal-amd64.raw.xz"
    local raw="$ESXI_IMAGE_DIR/talos-metal-amd64.raw"
    download "$TALOS_IMAGE_URL" "$xz"
    if [ ! -s "$raw" ]; then
      require_cmd xz
      if [ "$DRY_RUN" = "1" ]; then printf '+ xz -dk %q\n' "$xz"; else xz -dk "$xz"; fi
    fi
    DISK_VMDK="$ESXI_IMAGE_DIR/talos-metal-amd64.vmdk"
    [ -s "$DISK_VMDK" ] || run qemu-img convert -f raw -O vmdk -o subformat=streamOptimized "$raw" "$DISK_VMDK"
  fi
}

provision() {
  require_cmd govc
  require_cmd qemu-img
  [ -n "${ESXI_URL:-}" ] || die "请设置 ESXI_URL，例如 https://192.168.2.5"
  [ -n "${ESXI_USER:-}" ] || die "请设置 ESXI_USER"
  [ -n "${ESXI_PASSWORD:-}" ] || die "请设置 ESXI_PASSWORD"

  export GOVC_URL="$ESXI_URL" GOVC_USERNAME="$ESXI_USER" GOVC_PASSWORD="$ESXI_PASSWORD" GOVC_INSECURE=1
  prepare_image

  local i name seed
  for i in $(seq 1 "$VM_COUNT"); do
    name="${VM_NAME}-${i}"
    log "创建 $name"
    if govc vm.info "$name" >/dev/null 2>&1; then warn "已存在，跳过 $name"; continue; fi

    run govc datastore.mkdir -ds "$ESXI_DATASTORE" "$name" || true
    run govc datastore.upload -ds "$ESXI_DATASTORE" "$DISK_VMDK" "$name/disk.vmdk"

    run govc vm.create \
      -ds "$ESXI_DATASTORE" \
      -pool "$ESXI_RESOURCE_POOL" \
      -net "$ESXI_NETWORK" \
      -net.adapter vmxnet3 \
      -firmware "$ESXI_FIRMWARE" \
      -g "$ESXI_GUEST_ID" \
      -m "$VM_MEMORY" \
      -c "$VM_CPU" \
      -disk "$ESXI_DATASTORE/$name/disk.vmdk" \
      -disk.controller pvscsi \
      -on=false "$name"

    if [ "$GUEST" != "talos" ]; then
      check_ssh_key
      seed="$ESXI_IMAGE_DIR/seed-${name}"
      seed_iso "$seed" "$name" "$SSH_PUBLIC_KEY"
      run govc datastore.upload -ds "$ESXI_DATASTORE" "$seed/seed.iso" "$name/seed.iso"
      run govc device.cdrom.add -vm "$name"
      run govc device.cdrom.insert -vm "$name" -device cdrom-3000 -ds "$ESXI_DATASTORE" "$name/seed.iso"
    fi

    run govc vm.power -on "$name"
    [ "$DRY_RUN" = "1" ] && continue
    sleep 5
    govc device.info -vm "$name" 2>/dev/null | grep -E 'MAC Address|Summary' || true
    if [ "$GUEST" != "talos" ]; then
      govc guest.ip -vm "$name" 2>/dev/null || warn "$name 无 VMware Tools IP；请在 DHCP 租约里查 MAC。"
    else
      warn "Talos 没有 VMware Tools；请在 DHCP 租约或 ESXi 控制台查 IP。"
    fi
  done

  cat <<EOF2

下一步：
  Rocky / Ubuntu / openEuler: ssh $(guest_user)@<IP>；需要 K8s 时运行 bootstrap/node-k3s.sh（SSH_USER=$(guest_user)）
  Talos: 用 talosctl apply-config；ESXi 需在 VM 选项里确认串口/EFI 与 ISO 一致
  ESXi 的 DHCP 租约在 "网络 → 端口组 → 虚拟机" 或路由器里查 MAC。
EOF2
}
