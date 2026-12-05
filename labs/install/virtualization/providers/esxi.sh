#!/usr/bin/env bash
# VMware ESXi：govc 创建 VM，云镜像用 cloud-init seed ISO，Talos 用 raw 转 vmdk。

ESXI_DATASTORE="${ESXI_DATASTORE:-datastore1}"
ESXI_NETWORK="${ESXI_NETWORK:-VM Network}"
ESXI_RESOURCE_POOL="${ESXI_RESOURCE_POOL:-/Resources}"
ESXI_FIRMWARE="${ESXI_FIRMWARE:-efi}"
ESXI_IMAGE_DIR="${ESXI_IMAGE_DIR:-$IMAGE_DIR/esxi}"

prepare_image() {
  run mkdir -p "$ESXI_IMAGE_DIR"
  require_cmd qemu-img
  if [ "$GUEST" = "talos" ]; then
    if [ -z "$TALOS_IMAGE_URL" ]; then
      TALOS_IMAGE_URL="https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}/metal-amd64.raw.xz"
    fi
    local xz="$ESXI_IMAGE_DIR/talos-metal-amd64.raw.xz"
    local raw="$ESXI_IMAGE_DIR/talos-metal-amd64.raw"
    download "$TALOS_IMAGE_URL" "$xz"
    if [ ! -s "$raw" ]; then
      require_cmd xz
      run xz -dkf "$xz"
    fi
    DISK_VMDK="$ESXI_IMAGE_DIR/talos-metal-amd64.vmdk"
    if [ ! -s "$DISK_VMDK" ]; then
      run qemu-img convert -f raw -O vmdk -o subformat=streamOptimized "$raw" "$DISK_VMDK"
    fi
  else
    prepare_guest_qcow "$ESXI_IMAGE_DIR"
    local name
    name="$(basename "$QCOW_IMAGE" .qcow2)"
    DISK_VMDK="$ESXI_IMAGE_DIR/${name}.vmdk"
    if [ ! -s "$DISK_VMDK" ]; then
      run qemu-img convert -f qcow2 -O vmdk -o subformat=streamOptimized "$QCOW_IMAGE" "$DISK_VMDK"
    fi
  fi
}

provision() {
  require_cmd govc
  require_cmd qemu-img
  if [ "$DRY_RUN" != "1" ]; then
    [ -n "${ESXI_URL:-}" ] || die "请设置 ESXI_URL，例如 https://192.168.2.5"
    [ -n "${ESXI_USER:-}" ] || die "请设置 ESXI_USER"
    [ -n "${ESXI_PASSWORD:-}" ] || die "请设置 ESXI_PASSWORD"
  fi

  export GOVC_URL="$ESXI_URL" GOVC_USERNAME="$ESXI_USER" GOVC_PASSWORD="$ESXI_PASSWORD" GOVC_INSECURE=1
  prepare_image

  local i name seed ostype
  ostype="$(guest_esxi_ostype)"
  for i in $(seq 1 "$VM_COUNT"); do
    name="${VM_NAME}-${i}"
    log "创建 ${name}（${GUEST} / ${ostype}）"
    if govc vm.info "$name" >/dev/null 2>&1; then warn "已存在，跳过 $name"; continue; fi

    run govc datastore.mkdir -ds "$ESXI_DATASTORE" "$name" || true
    run govc datastore.upload -ds "$ESXI_DATASTORE" "$DISK_VMDK" "$name/disk.vmdk"

    run govc vm.create \
      -ds "$ESXI_DATASTORE" \
      -pool "$ESXI_RESOURCE_POOL" \
      -net "$ESXI_NETWORK" \
      -net.adapter vmxnet3 \
      -firmware "$ESXI_FIRMWARE" \
      -g "$ostype" \
      -m "$VM_MEMORY" \
      -c "$VM_CPU" \
      -disk "$ESXI_DATASTORE/$name/disk.vmdk" \
      -disk.controller pvscsi \
      -on=false "$name"

    if [ "$GUEST" != "talos" ]; then
      check_ssh_key
      seed="$ESXI_IMAGE_DIR/seed-${name}"
      seed_iso "$seed" "$name" "$SSH_PUBLIC_KEY" "$GUEST_USER"
      run govc datastore.upload -ds "$ESXI_DATASTORE" "$seed/seed.iso" "$name/seed.iso"
      run govc device.cdrom.add -vm "$name"
      run govc device.cdrom.insert -vm "$name" -device cdrom-3000 -ds "$ESXI_DATASTORE" "$name/seed.iso"
    fi

    run govc vm.power -on "$name"
    if [ "$DRY_RUN" != "1" ]; then
      sleep 5
      govc device.info -vm "$name" 2>/dev/null | grep -E 'MAC Address|Summary' || true
    fi
    if [ "$GUEST" = "talos" ]; then
      warn "Talos 没有 VMware Tools；请在 DHCP 租约或 ESXi 控制台查 IP。"
    elif [ "$DRY_RUN" != "1" ]; then
      govc guest.ip -vm "$name" 2>/dev/null || warn "$name 无 VMware Tools IP；请在 DHCP 租约里查 MAC。"
    fi
  done

  cat <<EOF2

下一步：
  $(if [ "$GUEST" = "talos" ]; then echo "Talos: 用 talosctl apply-config；ESXi 需在 VM 选项里确认串口/EFI 与 ISO 一致"; else echo "登录：ssh ${GUEST_USER}@<IP>；装 k3s 用 bootstrap/node-k3s.sh"; fi)
  ESXi 的 DHCP 租约在 "网络 → 端口组 → 虚拟机" 或路由器里查 MAC。

EOF2
}
