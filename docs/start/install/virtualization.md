---
level: "L1 · 基础"
difficulty: "入门到进阶"
duration: "45 分钟"
prereq: "PVE / ESXi / VMware Workstation 任一环境"
---

# 在 PVE / ESXi / Workstation 上一键创建实验 VM

> 前面几章都假设「机器已经准备好了」。这一页解决机器从哪来：用一套脚本，在 Proxmox VE、VMware ESXi、VMware Workstation 上创建 Rocky Linux 9 或 Talos Linux 实验机，再接到 k3s、kubeadm、Talos 的安装章节。

::: info 本文清单
脚本位于 [`labs/install/virtualization/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/virtualization)，包含 PVE / ESXi / Workstation 三个 provider、cloud-init、Talos raw 镜像和 k3s/Talos bootstrap。
:::

## 支持矩阵

| 平台 | 命令 | Rocky | Talos | 说明 |
| --- | --- | --- | --- | --- |
| Proxmox VE | `--platform pve` | ✅ cloud-init | ✅ raw 磁盘 | 在 PVE 宿主机 root 下运行 |
| VMware ESXi | `--platform esxi` | ✅ seed ISO | ✅ raw→vmdk | 需要 `govc`、`qemu-img` |
| VMware Workstation | `--platform workstation` | ✅ seed ISO | ✅ raw→vmdk | 需要 `vmrun`、`qemu-img` |

> “ESXi workstation” 这里按 **VMware Workstation** 处理；ESXi 主机用 `--platform esxi`。两者脚本不同。

## 一键流程

<StepRows
  title="从零到可 SSH 的实验机"
  :steps="[
    '选平台与 guest|external',
    '准备镜像 / 工具|backend',
    '创建 VM 并启动|messagebus',
    'Rocky 注入 SSH<br/>Talos 进维护模式|security',
    'SSH / talosctl 接管|cloud',
  ]"
  :per-row="3"
/>

## 前置条件

- **PVE**：PVE 7/8，宿主机 root，`qm`、`pvesm` 可用；存储支持 cloud-init（`local-lvm` 可以）。
- **ESXi**：ESXi 7/8，`govc`、`qemu-img`、`cloud-localds` 或 `genisoimage`；有 datastore 和 portgroup。
- **Workstation**：Workstation 17 / Fusion，`vmrun`、`qemu-img`；网络用 bridged。
- **通用**：Rocky 用 SSH 公钥（默认 `~/.ssh/id_ed25519.pub`）；Talos 需要 `talosctl`。
- **网络**：准备一个 DHCP 网段，或 PVE 静态 IP 段；不要和 Pod/Service CIDR 冲突。

## 快速开始

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/virtualization
cp config/lab.env.example config/lab.env
$EDITOR config/lab.env
```

### Proxmox VE + Rocky

```bash
./deploy.sh --platform pve --guest rocky --count 3
```

脚本会下载 Rocky GenericCloud qcow2、创建 3 台 VM、导入磁盘、挂 cloud-init 盘、注入 SSH 公钥并启动。静态 IP：

```bash
./deploy.sh --platform pve --guest rocky --count 3 \
  --ip-mode static --ip-base 192.168.2.11 --gateway 192.168.2.1
```

### Proxmox VE + Talos

```bash
TALOS_VERSION=v1.14.0 ./deploy.sh --platform pve --guest talos --count 5
```

Talos 没有 SSH；创建后从 DHCP 租约或 PVE 控制台看 IP，然后：

```bash
export TALOSCONFIG=$PWD/talos-out/talosconfig
talosctl apply-config --insecure -n 192.168.2.11 --file talos-out/controlplane.yaml
talosctl bootstrap -n 192.168.2.11
```

更完整的批量流程用 `bootstrap/talos.sh`。

### ESXi + Rocky

```bash
export ESXI_URL=https://192.168.2.5
export ESXI_USER=root
export ESXI_PASSWORD='...'
./deploy.sh --platform esxi --guest rocky --count 3 \
  --network 'VM Network' --storage datastore1
```

ESXi 没有 cloud-init 数据源，脚本会生成 `seed.iso` 并通过 CD-ROM 挂载；Rocky 首次启动读取 SSH 公钥。

### VMware Workstation + Rocky

```bash
./deploy.sh --platform workstation --guest rocky --count 3
```

默认目录 `$HOME/vmware/k8s-lab`，每台一个目录 + `.vmx`；用 `vmrun` 启动。Workstation 建议用 DHCP 保留，脚本不写静态网络配置。

## 参数与 IP 规划

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--count` | 3 | VM 数量 |
| `--name` | lab | 名称前缀 |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格 |
| `--ip-mode` | dhcp | PVE 支持 static |
| `--ip-base` | 192.168.2.10 | 静态起始地址 |
| `--gateway` / `--cidr` | 192.168.2.1 / 24 | 静态网络 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | Rocky 公钥 |
| `--dry-run` | off | 只打印命令 |

IP 规划建议：

- 控制面：`.11–.13`，worker：`.21–.22`
- VIP：`.100`（kube-vip / Talos VIP / MetalLB 地址池不要重叠）
- Pod CIDR：`10.244.0.0/16`，Service CIDR：`10.96.0.0/12`，不要和宿主机网段冲突

## Rocky 之后：装 k3s

```bash
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" ./bootstrap/rocky-k3s.sh
```

脚本用 SSH 在首台装 `k3s server --cluster-init`，其余节点用 token 加入，最后把 kubeconfig 拉到 `~/.kube/k3s-lab.yaml`。要 kubeadm，按 [kubeadm 章节](kubeadm) 在 Rocky 上准备节点即可。

## Talos 之后：配置与 bootstrap

```bash
CP_IPS="192.168.2.11 192.168.2.12 192.168.2.13" \
WORKER_IPS="192.168.2.21 192.168.2.22" \
VIP=192.168.2.100 \
./bootstrap/talos.sh
```

脚本生成 `talos-out/` 配置，逐台 `apply-config`，bootstrap 第一台控制面，导出 kubeconfig。Talos 默认不装 CNI，装 Cilium/Calico 后节点才会 Ready；VIP 需要和 Talos machine config 的网卡配置一致。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| PVE 导入磁盘后 VM 不启动 | `qm importdisk` 的卷名带 `unused0:` | 脚本已去掉前缀；检查 `qm config <vmid>` 的 `scsi0` |
| Rocky 无法 SSH | cloud-init 没读到 seed，或公钥路径错 | PVE 看 `qm cloudinit dump`；ESXi/Workstation 看 CD-ROM 是否挂载 `seed.iso` |
| Rocky 没有 IP | DHCP 未分配 / 网桥错 | PVE 检查 `--net0` 的 bridge；ESXi/Workstation 检查端口组/桥接 |
| Talos 找不到 IP | 没有 guest agent | 从 DHCP 租约、PVE/ESXi 控制台或 `ip neigh` 查 MAC |
| Workstation 启动报 VMX 错 | `firmware`/磁盘格式不匹配 | 确认 Workstation 17+，`disk.vmdk` 为 monolithicSparse |
| `govc` 403/权限错 | 账号权限不足 | 用 root 或具备 VM/数据存储/网络权限的账号 |
| 静态 IP 冲突 | 地址池和 DHCP 重叠 | 在路由器排除静态段，或全部用 DHCP 保留 |

## 安全与清理

- `config/lab.env` 含 ESXi 密码，已被 `.gitignore` 忽略；不要提交。
- PVE/ESXi 脚本会创建 VM 和磁盘，先在测试 datastore 跑 `--dry-run`。
- 清理：PVE `qm destroy <vmid>`；ESXi `govc vm.destroy <name>`；Workstation `vmrun stop` 后删目录。
- 实验网不要暴露到公网；Talos 的 50000 端口、K8s API 只对实验网开放。

## 本文清单文件

| 文件 | 说明 |
| --- | --- |
| `deploy.sh` | 统一入口，解析平台/guest/规格 |
| `lib/common.sh` | 日志、下载、IP、cloud-init seed |
| `providers/pve.sh` | PVE `qm` + cloud-init |
| `providers/esxi.sh` | ESXi `govc` + vmdk + seed ISO |
| `providers/workstation.sh` | Workstation `.vmx` + `vmrun` |
| `bootstrap/rocky-k3s.sh` | Rocky 上装 k3s 集群 |
| `bootstrap/talos.sh` | Talos apply-config + bootstrap |
| `config/lab.env.example` | 平台、规格、IP 示例 |
| `config/.gitignore` | 忽略 `lab.env` |
