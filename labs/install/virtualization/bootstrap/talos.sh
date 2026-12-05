#!/usr/bin/env bash
# 对已启动的 Talos 节点下发配置并 bootstrap（可选）。
# 用法：CP_IPS="192.168.2.11 192.168.2.12 192.168.2.13" WORKER_IPS="192.168.2.21 192.168.2.22" VIP=192.168.2.100 ./talos.sh
set -euo pipefail

CP_IPS="${CP_IPS:?请设置 CP_IPS}"
WORKER_IPS="${WORKER_IPS:-}"
VIP="${VIP:?请设置 VIP，例如 192.168.2.100}"
CLUSTER_NAME="${CLUSTER_NAME:-lab}"
TALOS_VERSION="${TALOS_VERSION:-}"
OUT_DIR="${OUT_DIR:-$PWD/talos-out}"
TALOSCONFIG="${TALOSCONFIG:-$OUT_DIR/talosconfig}"

read -r -a CPS <<<"$(echo "$CP_IPS" | tr ',' ' ')"
read -r -a WKS <<<"$(echo "$WORKER_IPS" | tr ',' ' ')"

log() { printf '\033[1;34m[talos]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

command -v talosctl >/dev/null || die "缺少 talosctl"
[ "${#CPS[@]}" -ge 1 ] || die "CP_IPS 为空"
mkdir -p "$OUT_DIR"

GEN_ARGS=(gen config "$CLUSTER_NAME" "https://${VIP}:6443" --output-dir "$OUT_DIR")
talosctl "${GEN_ARGS[@]}"

for ip in "${CPS[@]}"; do
  log "下发控制面配置：$ip"
  talosctl apply-config --insecure --nodes "$ip" --file "$OUT_DIR/controlplane.yaml"
done
for ip in "${WKS[@]:-}"; do
  [ -n "$ip" ] || continue
  log "下发工作节点配置：$ip"
  talosctl apply-config --insecure --nodes "$ip" --file "$OUT_DIR/worker.yaml"
done

log "bootstrap 第一个控制面：${CPS[0]}"
talosctl bootstrap --nodes "${CPS[0]}" --talosconfig "$TALOSCONFIG"
talosctl kubeconfig --nodes "${CPS[0]}" --talosconfig "$TALOSCONFIG" "$HOME/.kube/talos-lab.yaml"
log "kubeconfig: $HOME/.kube/talos-lab.yaml"
log "Talos 默认不装 CNI；请装 Cilium/Calico 后节点才会 Ready。"
