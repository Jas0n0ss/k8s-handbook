---
level: "L1 · 基础"
difficulty: "入门到进阶"
duration: "50 分钟"
prereq: "PVE / ESXi / VMware Workstation 任一环境"
---

# 在 PVE / ESXi / Workstation 上一键创建实验 VM

> 前面几章都假设「机器已经准备好了」。这一页解决机器从哪来：用一套脚本，在 Proxmox VE、VMware ESXi、VMware Workstation 上创建 Rocky Linux 9、Ubuntu 24.04、openEuler 24.03 或 Talos 实验机，再接到 k3s、kubeadm、Talos 的安装章节。不想记参数时直接运行 `./deploy.sh`，脚本会逐项提问。

::: info 本文清单
脚本位于 [`labs/install/virtualization/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/virtualization)，包含 PVE / ESXi / Workstation 三个 provider、交互式入口、cloud-init 与 k3s/Talos bootstrap。
:::

## 支持矩阵

| 平台 | 命令 | Linux 云镜像 | Talos | 说明 |
| --- | --- | --- | --- | --- |
| Proxmox VE | `--platform pve` | 支持 cloud-init | 支持 raw 磁盘 | 在 PVE 宿主机 root 下运行 |
| VMware ESXi | `--platform esxi` | 支持 seed ISO | 支持 raw→vmdk | 需要 `govc`、`qemu-img` |
| VMware Workstation | `--platform workstation` | 支持 seed ISO | 支持 raw→vmdk | 需要 `vmrun`、`qemu-img` |

Linux 云镜像是 qcow2，三个发行版走同一套 cloud-init 流程：

| guest | 镜像 | 默认登录用户 | 包管理 |
| --- | --- | --- | --- |
| `rocky` | Rocky 9 GenericCloud | `rocky` | dnf |
| `ubuntu` | Ubuntu 24.04 Noble cloud | `ubuntu` | apt |
| `openeuler` | openEuler 24.03 LTS cloud（`.xz`） | `openeuler` | dnf |
| `talos` | Talos metal raw | 无 SSH | 无 |

> "ESXi workstation" 这里按 **VMware Workstation** 处理；ESXi 主机用 `--platform esxi`。两者脚本不同。

## 一键流程

<StepRows
  title="从零到可 SSH 的实验机"
  :steps="[
    '选平台与 guest|external',
    '准备镜像 / 工具|backend',
    '创建 VM 并启动|messagebus',
    '云镜像注入公钥<br/>Talos 进维护模式|security',
    'SSH / talosctl 接管|cloud',
  ]"
  :per-row="3"
/>

## 前置条件

- **PVE**：PVE 7/8，宿主机 root，`qm`、`pvesm` 可用；存储支持 cloud-init（`local-lvm` 可以）。
- **ESXi**：ESXi 7/8，`govc`、`qemu-img`、`cloud-localds` 或 `genisoimage`；有 datastore 和 portgroup。
- **Workstation**：Workstation 17 / Fusion，`vmrun`、`qemu-img`；网络用 bridged。
- **Linux 云镜像**：一个 SSH 公钥（默认 `~/.ssh/id_ed25519.pub`）；openEuler 镜像由脚本自动解压，需要 `xz`。
- **Talos**：`talosctl`，版本与创建时用的 `TALOS_VERSION` 同一 minor。
- **网络**：准备一个 DHCP 网段，或 PVE 静态 IP 段；不要和 Pod/Service CIDR 冲突。

## 交互式创建

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/virtualization
./deploy.sh
```

没有参数、且当前是终端时，脚本依次询问：

```text
[lab] 交互式创建实验 VM，直接回车使用中括号里的默认值
  平台（pve esxi workstation） [pve]:
  guest 系统（rocky ubuntu openeuler talos） [rocky]:
  VM 数量 [3]:
  名称前缀 [lab]:
  每台 vCPU [2]:
  每台内存 MB [4096]:
  每台磁盘，例如 20G [20G]:
  地址模式（dhcp static） [dhcp]:
  SSH 公钥路径 [/Users/you/.ssh/id_ed25519.pub]:
  登录用户（留空用默认） []:
  VMID 起始值 [900]:
  PVE 存储 [local-lvm]:
  PVE 网桥 [vmbr0]:
  只打印命令，不实际创建（y/n） [n]:
```

最后打印一份摘要，确认后开始创建。`--interactive` 可以在带参数时强制进入问答；参数里已经给过的值会作为默认值。

## 非交互式

```bash
cp config/lab.env.example config/lab.env
$EDITOR config/lab.env
```

`lab.env` 里的值会被读取为默认值，再用参数覆盖。批量场景直接写全参数：

### Proxmox VE + Ubuntu

```bash
./deploy.sh --platform pve --guest ubuntu --count 3
```

脚本下载 Ubuntu Noble cloud 镜像、创建 3 台 VM、导入磁盘、挂 cloud-init 盘、注入公钥并启动。静态 IP：

```bash
./deploy.sh --platform pve --guest ubuntu --count 3 \
  --ip-mode static --ip-base 192.168.2.11 --gateway 192.168.2.1
```

### Proxmox VE + openEuler

```bash
./deploy.sh --platform pve --guest openeuler --count 3
```

镜像默认取 `repo.openeuler.org` 的 24.03 LTS 云镜像。首次运行会下载 `~500 MB` 的 `.xz` 并解压成 qcow2，之后再建 VM 直接用缓存。

### Proxmox VE + Rocky

```bash
./deploy.sh --platform pve --guest rocky --count 3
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

### ESXi + Ubuntu / openEuler

```bash
export ESXI_URL=https://192.168.2.5
export ESXI_USER=root
export ESXI_PASSWORD='ChangeMe-esxi'
./deploy.sh --platform esxi --guest ubuntu --count 3
```

```bash
./deploy.sh --platform esxi --guest openeuler --count 3
```

ESXi 没有 cloud-init 数据源，脚本会生成 `seed.iso` 并通过 CD-ROM 挂载；首次启动读取公钥。openEuler 的 guest OS 类型按 RHEL 9 登记，`govc vm.create` 的 `-g` 用 `rhel9_64Guest`。

### VMware Workstation + 任一 Linux

```bash
./deploy.sh --platform workstation --guest ubuntu --count 3
```

默认目录 `$HOME/vmware/k8s-lab`，每台一个目录 + `.vmx`；用 `vmrun` 启动。Workstation 建议用 DHCP 保留，脚本不写静态网络配置。

## 参数与 IP 规划

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--guest` | rocky | rocky / ubuntu / openeuler / talos |
| `--count` | 3 | VM 数量 |
| `--name` | lab | 名称前缀 |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格 |
| `--ip-mode` | dhcp | PVE 支持 static |
| `--ip-base` / `--gateway` / `--cidr` | 192.168.2.10 / .1 / 24 | 静态网络 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | 云镜像公钥 |
| `--dry-run` | off | 只打印命令 |

IP 规划建议：

- 控制面：`.11–.13`，worker：`.21–.22`
- VIP：`.100`（kube-vip / Talos VIP / MetalLB 地址池不要重叠）
- Pod CIDR：`10.244.0.0/16`，Service CIDR：`10.96.0.0/12`，不要和宿主机网段冲突

## 创建之后：装 k3s 或 kubeadm

三个发行版都能直接用 k3s 安装脚本，指定 SSH 用户即可：

```bash
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" SSH_USER=ubuntu ./bootstrap/node-k3s.sh
```

```bash
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" SSH_USER=openeuler ./bootstrap/node-k3s.sh
```

脚本在第一台装 `k3s server --cluster-init`，其余节点用 token 加入，最后把 kubeconfig 拉到 `~/.kube/k3s-lab.yaml`。要 kubeadm，按 [kubeadm 章节](kubeadm) 准备节点：Rocky/openEuler 用 `prepare-node.sh`，Ubuntu 用 `labs/start/environment/prepare-node-ubuntu.sh`。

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
| 云镜像无法 SSH | cloud-init 没读到 seed，或公钥路径错 | PVE 看 `qm cloudinit dump`；ESXi/Workstation 看 CD-ROM 是否挂载 `seed.iso` |
| Ubuntu 登录提示 Permission denied | 用错用户名 | Ubuntu 是 `ubuntu`，Rocky 是 `rocky`，openEuler 是 `openeuler` |
| openEuler 下载后没有 qcow2 | 只下到 `.xz`，解压失败 | 确认装了 `xz`；脚本会在解压失败时退出并报路径 |
| openEuler 首次启动慢 | cloud-init 在扩容根分区 | 等 1–2 分钟看控制台；`systemctl status cloud-init` |
| Talos 找不到 IP | 没有 guest agent | 从 DHCP 租约、PVE/ESXi 控制台或 `ip neigh` 查 MAC |
| Workstation 启动报 VMX 错 | `firmware`/磁盘格式不匹配 | 确认 Workstation 17+，`disk.vmdk` 为 monolithicSparse |
| `govc` 403/权限错 | 账号权限不足 | 用 root 或具备 VM/数据存储/网络权限的账号 |
| 静态 IP 冲突 | 地址池和 DHCP 重叠 | 在路由器排除静态段，或全部用 DHCP 保留 |

## 安全与清理

- `config/lab.env` 含 ESXi 密码，已被 `.gitignore` 忽略；不要提交。
- 云镜像默认禁用密码登录，只认注入的公钥；`GUEST_USER` 换用户时公钥会写到新账号。
- PVE/ESXi 脚本会创建 VM 和磁盘，先在测试 datastore 跑 `--dry-run`。
- 清理：PVE `qm destroy <vmid>`；ESXi `govc vm.destroy <name>`；Workstation `vmrun stop` 后删目录。
- 实验网不要暴露到公网；Talos 的 50000 端口、K8s API 只对实验网开放。

## 本文清单文件

| 文件 | 说明 |
| --- | --- |
| `deploy.sh` | 统一入口：参数解析、交互式问答、平台分发 |
| `lib/common.sh` | 日志、下载、镜像映射、IP、cloud-init seed |
| `providers/pve.sh` | PVE `qm` + cloud-init |
| `providers/esxi.sh` | ESXi `govc` + vmdk + seed ISO |
| `providers/workstation.sh` | Workstation `.vmx` + `vmrun` |
| `bootstrap/node-k3s.sh` | Linux 发行版通用的 k3s 安装 |
| `bootstrap/rocky-k3s.sh` | 兼容入口，等价于 `SSH_USER=rocky` 的 node-k3s |
| `bootstrap/talos.sh` | Talos apply-config + bootstrap |
| `config/lab.env.example` | 平台、镜像、规格、IP 示例 |
| `config/.gitignore` | 忽略 `lab.env` |
