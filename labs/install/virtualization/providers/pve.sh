#!/usr/bin/env bash
# Proxmox VE：qm + cloud-init（Rocky / Ubuntu / openEuler）或 raw 磁盘（Talos）。
# 在 PVE 宿主机上以 root 执行。

PVE_STORAGE="${PVE_STORAGE:-local-lvm}"
PVE_BRIDGE="${PVE_BRIDGE:-vmbr0}"
PVE_IMAGE_DIR="${PVE_IMAGE_DIR:-/var/lib/vz/template/iso}"

prepare_image() {
  mkdir -p "$PVE_IMAGE_DIR"
  if [ "$GUEST" != "talos" ]; then
    cloud_image "$PVE_IMAGE_DIR" qemu-guest-agent
    IMAGE="$CLOUD_IMAGE"
    IMAGE_FORMAT="qcow2"
  else
    local name="talos-${TALOS_VERSION:-custom}-metal-amd64.raw"
    TALOS_ARCHIVE="$PVE_IMAGE_DIR/${name}.xz"
    if [ -z "$TALOS_IMAGE_URL" ]; then
      TALOS_IMAGE_URL="https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}/metal-amd64.raw.xz"
    fi
    download "$TALOS_IMAGE_URL" "$TALOS_ARCHIVE"
    IMAGE="$PVE_IMAGE_DIR/$name"
    if [ ! -s "$IMAGE" ]; then
      require_cmd xz
      if [ "$DRY_RUN" = "1" ]; then
        printf '+ xz -dk %q\n' "$TALOS_ARCHIVE"
      else
        xz -dk "$TALOS_ARCHIVE"
      fi
    fi
    IMAGE_FORMAT="raw"
  fi
}

wait_guest_ip() {
  local vmid="$1"
  # cloud-init 系统带 qemu-guest-agent 时可直接拿到地址；Talos 没有 agent。
  if [ "$GUEST" != "talos" ]; then
    if run qm guest cmd "$vmid" network-get-interfaces >/dev/null 2>&1; then
      run qm guest cmd "$vmid" network-get-interfaces
    else
      warn "VM $vmid 没有 guest agent 地址，请在 DHCP 租约里查 MAC。"
    fi
 fi
}

provision() {
  require_cmd qm
  require_cmd pvesm
  [ "$DRY_RUN" = "1" ] || [ "$(id -u)" -eq 0 ] || die "PVE 脚本需要在 PVE 宿主机 root 下执行"

  prepare_image
  local i vmid name ip
  for i in $(seq 1 "$VM_COUNT"); do
    vmid=$((VMID_BASE + i))
    name="${VM_NAME}-${i}"
    ip="$(ip_at "$IP_BASE" $((i - 1)))"

    if qm status "$vmid" >/dev/null 2>&1; then
      warn "VMID $vmid 已存在，跳过 $name"
      continue
    fi

    log "创建 $name（VMID $vmid）"
    run qm create "$vmid" \
      --name "$name" \
      --memory "$VM_MEMORY" \
      --cores "$VM_CPU" \
      --cpu host \
      --ostype l26 \
      --scsihw virtio-scsi-pci \
      --net0 "virtio,bridge=${PVE_BRIDGE}" \
      --agent enabled=1

    local imported volume
    if [ "$DRY_RUN" = "1" ]; then
      printf '+ qm importdisk %q %q %q --format %q\n' "$vmid" "$IMAGE" "$PVE_STORAGE" "$IMAGE_FORMAT"
      volume="${PVE_STORAGE}:vm-${vmid}-disk-0"
    else
      imported=$(qm importdisk "$vmid" "$IMAGE" "$PVE_STORAGE" --format "$IMAGE_FORMAT")
      echo "$imported"
      volume=$(printf '%s\n' "$imported" | sed -n "s/.*as '\([^']*\)'.*/\1/p" | tail -1)
      volume="${volume#unused0:}"
      [ -n "$volume" ] || die "无法解析 importdisk 输出：$imported"
    fi

    run qm set "$vmid" --scsi0 "$volume" --boot order=scsi0
    if [ "$GUEST" = "talos" ]; then
      run qm set "$vmid" --serial0 socket --vga serial0
    else
      # 云镜像只有几 GB，按 --disk 扩容；cloud-init growpart 首次启动时扩分区。
      run qm resize "$vmid" scsi0 "$VM_DISK" || warn "磁盘已不小于 $VM_DISK，保持原大小"
      # openEuler 镜像的内核参数不一定带 ttyS0，保留默认 VGA 控制台。
      if [ "$GUEST" = "openeuler" ]; then
        run qm set "$vmid" --serial0 socket
      else
        run qm set "$vmid" --serial0 socket --vga serial0
      fi
    fi

    if [ "$GUEST" != "talos" ]; then
      check_ssh_key
      local ipconfig="ip=dhcp"
      if [ "$IP_MODE" = "static" ]; then ipconfig="ip=${ip}/${IP_CIDR},gw=${IP_GATEWAY}"; fi
      run qm set "$vmid" \
        --ide2 "${PVE_STORAGE}:cloudinit" \
        --ciuser "$(guest_user)" \
        --sshkeys "$SSH_PUBLIC_KEY" \
        --ipconfig0 "$ipconfig" \
        --nameserver "$IP_DNS"
      run qm cloudinit update "$vmid"
    fi

    run qm start "$vmid"
    log "已启动 $name；配置："
    run qm config "$vmid" | sed -n '1,24p'
    wait_guest_ip "$vmid"
    if [ "$GUEST" != "talos" ] && [ "$IP_MODE" = "static" ]; then
      log "静态地址：$ip（SSH: ssh $(guest_user)@$ip）"
    fi
  done

  cat <<EOF

下一步：
  Rocky / Ubuntu / openEuler: ssh $(guest_user)@<IP>；需要 K8s 时运行 bootstrap/node-k3s.sh（SSH_USER=$(guest_user)）
  Talos: 用 talosctl 对每台节点 apply-config，再 bootstrap
  DHCP 环境请在路由器/PVE 里按 MAC 做地址保留，否则 Talos 的 IP 只能从租约查。

EOF
}
