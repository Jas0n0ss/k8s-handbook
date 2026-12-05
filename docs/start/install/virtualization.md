---
level: "L1 · 基础"
difficulty: "入门到进阶"
duration: "45 分钟"
prereq: "PVE / ESXi / VMware Workstation 任一环境"
---

# 在 PVE / ESXi / Workstation 上一键创建实验 VM

> 前面几章都假设「机器已经准备好了」。这一页解决机器从哪来：用一套脚本，在 Proxmox VE、VMware ESXi、VMware Workstation 上创建 Rocky Linux 9、Ubuntu LTS、openEuler LTS 或 Talos Linux 实验机，再接到 k3s、kubeadm、Talos 的安装章节。

::: info 本文清单
脚本位于 [`labs/install/virtualization/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/virtualization)，包含交互向导、PVE / ESXi / Workstation 三个 provider、Rocky / Ubuntu / openEuler 的 cloud-init、Talos raw 镜像和 k3s/Talos bootstrap。
:::

## 支持矩阵

| 平台 | 命令 | Rocky / Ubuntu / openEuler | Talos | 说明 |
| --- | --- | --- | --- | --- |
| Proxmox VE | `--platform pve` | 支持 PVE cloud-init 盘 | 支持 raw 磁盘 | 在 PVE 宿主机 root 下运行 |
| VMware ESXi | `--platform esxi` | 支持 seed ISO | 支持 raw→vmdk | 需要 `govc`、`qemu-img` |
| VMware Workstation | `--platform workstation` | 支持 seed ISO | 支持 raw→vmdk | 需要 `vmrun`、`qemu-img` |

| Guest | `--guest` | 默认版本 | 镜像 | 登录用户 |
| --- | --- | --- | --- | --- |
| Rocky Linux | `rocky` | 9（latest） | GenericCloud qcow2 | `rocky` |
| Ubuntu | `ubuntu` | 24.04 LTS，可选 26.04 LTS | 官方 cloud image | `ubuntu` |
| openEuler | `openeuler` | 24.03 LTS SP4 | 官方 `virtual_machine_img` qcow2 + `virt-customize` 装 cloud-init | `openeuler` |
| Talos Linux | `talos` | 需指定，如 v1.14.0 | `metal-amd64.raw.xz` | 无 SSH，用 `talosctl` |

> “ESXi workstation” 这里按 **VMware Workstation** 处理；ESXi 主机用 `--platform esxi`。两者脚本不同。

## 一键流程

<StepRows
  title="从零到可 SSH 的实验机"
  :steps="[
    '选平台与 guest|external',
    '准备镜像 / 工具|backend',
    '创建 VM 并启动|messagebus',
    'cloud-init 注入 SSH<br/>Talos 进维护模式|security',
    'SSH / talosctl 接管|cloud',
  ]"
  :per-row="3"
/>

## 前置条件

- **PVE**：PVE 7/8，宿主机 root，`qm`、`pvesm` 可用；存储支持 cloud-init（`local-lvm` 可以）。
- **ESXi**：ESXi 7/8，`govc`、`qemu-img`、`cloud-localds` 或 `genisoimage`；有 datastore 和 portgroup。
- **Workstation**：Workstation 17 / Fusion，`vmrun`、`qemu-img`；网络用 bridged。
- **通用**：Rocky / Ubuntu / openEuler 用 SSH 公钥（默认 `~/.ssh/id_ed25519.pub`）；Talos 需要 `talosctl`。
- **openEuler**：官方 qcow2 面向手工登录，不保证带 cloud-init，脚本先用 `virt-customize` 装好 cloud-init、growpart 和 guest agent。运行脚本的机器需要 libguestfs（PVE / Debian：`apt install libguestfs-tools`；RHEL 系：`dnf install guestfs-tools`）。
- **网络**：准备一个 DHCP 网段，或 PVE 静态 IP 段；不要和 Pod/Service CIDR 冲突。

## 快速开始

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/virtualization
./deploy.sh
```

### 交互向导

在终端里不带参数运行 `./deploy.sh` 就进入向导。每一项都带默认值，回车即采用：

| 步骤 | 问什么 | 默认 |
| --- | --- | --- |
| 平台与系统 | 平台、guest、系统版本（openEuler 还会问镜像站） | `pve` / `rocky` |
| 规格 | 数量、名称前缀、`2c4g` / `4c8g` / `8c16g` / 自定义、磁盘 | 3 台 `2c4g`、20G |
| 网络 | DHCP 或静态（PVE），静态时问起始地址、掩码、网关、DNS | DHCP |
| 平台参数 | PVE 存储/网桥/VMID；ESXi 地址/账号/密码（不回显）/Datastore/端口组；Workstation 目录 | 见 `lab.env.example` |
| 登录 | SSH 公钥、登录用户 | 自动读取 `~/.ssh/*.pub` |

SSH 公钥一栏可以直接回车用自动读取的本地公钥，也可以输入路径、粘贴 `ssh-...` 公钥（保存为 `config/lab_ssh_key.pub`），或输入 `gen` 生成 `~/.ssh/id_ed25519`。

答完后脚本把结果写入 `config/lab.env`（权限 600，旧文件留 `.bak`），打印摘要并询问是否立即创建。这个文件之后就是默认值：

```bash
./deploy.sh -i                          # 以 lab.env 为默认值重走向导
./deploy.sh --config config/lab.env -y  # 不问，直接创建
```

下面的例子都是非交互写法，适合脚本化；参数和向导可以混用（`-i` 加参数时，参数成为向导默认值）。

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

### Proxmox VE + Ubuntu

```bash
./deploy.sh --platform pve --guest ubuntu --count 3 --size 4c8g --disk 40G
# Ubuntu 26.04
./deploy.sh --platform pve --guest ubuntu --release 26.04 --count 3
```

Ubuntu 云镜像只有约 3.5G，脚本会按 `--disk` 扩容，首次启动由 cloud-init growpart 扩分区。镜像不带 qemu-guest-agent：PVE 宿主机装了 `libguestfs-tools` 时脚本会补装，否则 `qm guest` 拿不到 IP，需要看 DHCP 租约或用静态 IP。

### Proxmox VE + openEuler

```bash
apt install -y libguestfs-tools   # 只需一次
./deploy.sh --platform pve --guest openeuler --count 3 \
  --ip-mode static --ip-base 192.168.2.11 --gateway 192.168.2.1
```

首次运行会下载约 800MB 的 `openEuler-24.03-LTS-SP4-x86_64.qcow2.xz`、解压，再用 `virt-customize` 在副本里 `dnf install cloud-init cloud-utils-growpart qemu-guest-agent`，结果缓存为 `openeuler-24.03-LTS-SP4-cloudinit-qemu-guest-agent.qcow2`，之后创建直接复用。国内网络可设 `OPENEULER_MIRROR=https://mirrors.huaweicloud.com/openeuler`。

### ESXi + Rocky / Ubuntu / openEuler

```bash
export ESXI_URL=https://192.168.2.5
export ESXI_USER=root
export ESXI_PASSWORD='...'
export ESXI_DATASTORE=datastore1 ESXI_NETWORK='VM Network'
./deploy.sh --platform esxi --guest rocky --count 3
./deploy.sh --platform esxi --guest ubuntu --count 3
./deploy.sh --platform esxi --guest openeuler --count 3
```

ESXi 没有 cloud-init 数据源，脚本会生成 `seed.iso` 并通过 CD-ROM 挂载；首次启动读取 SSH 公钥并安装 open-vm-tools（Ubuntu 镜像已自带）。Guest 类型分别用 `rhel9_64Guest`、`ubuntu64Guest`、`other5xLinux64Guest`；openEuler 默认 BIOS 引导，其余 EFI，可用 `ESXI_FIRMWARE` 覆盖。

### VMware Workstation + Rocky / Ubuntu / openEuler

```bash
./deploy.sh --platform workstation --guest rocky --count 3
./deploy.sh --platform workstation --guest ubuntu --count 3
```

openEuler 同样需要 `virt-customize`。Windows 上可在 WSL 里安装 libguestfs；macOS 没有 libguestfs，可以在任意 Linux 机器上跑一次生成定制镜像，再用 `OPENEULER_IMAGE_URL=file:///path/to/openeuler-24.03-LTS-SP4-cloudinit-open-vm-tools.qcow2 OPENEULER_CUSTOMIZE=0` 复用。

默认目录 `$HOME/vmware/k8s-lab`，每台一个目录 + `.vmx`；用 `vmrun` 启动。Workstation 建议用 DHCP 保留，脚本不写静态网络配置。

## 参数与 IP 规划

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `-i` / `--interactive` | 无参数时自动 | 交互向导 |
| `-y` / `--yes` | off | 跳过确认 |
| `--config` | `config/lab.env` | 变量文件 |
| `--guest` | rocky | `rocky` / `ubuntu` / `openeuler` / `talos` |
| `--release` | 按系统 | Ubuntu `24.04`/`26.04`，openEuler `24.03-LTS-SP4`，Talos 版本 |
| `--count` | 3 | VM 数量 |
| `--name` | lab | 名称前缀 |
| `--size` | 2c4g | 规格简写，如 `4c8g` |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格；云镜像扩容到 `--disk` |
| `--ip-mode` | dhcp | PVE 支持 static |
| `--ip-base` | 192.168.2.10 | 静态起始地址 |
| `--gateway` / `--cidr` | 192.168.2.1 / 24 | 静态网络 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | cloud-init 注入的公钥 |
| `--user` | 按系统 | 登录用户，默认 `rocky` / `ubuntu` / `openeuler` |
| `--dry-run` | off | 只打印命令 |

IP 规划建议：

- 控制面：`.11–.13`，worker：`.21–.22`
- VIP：`.100`（kube-vip / Talos VIP / MetalLB 地址池不要重叠）
- Pod CIDR：`10.244.0.0/16`，Service CIDR：`10.96.0.0/12`，不要和宿主机网段冲突

## Rocky / Ubuntu / openEuler 之后：装 k3s

```bash
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" ./bootstrap/node-k3s.sh
# Ubuntu / openEuler 换登录用户
LAB_IPS="..." SSH_USER=ubuntu ./bootstrap/node-k3s.sh
LAB_IPS="..." SSH_USER=openeuler ./bootstrap/node-k3s.sh
```

脚本用 SSH 在首台装 `k3s server --cluster-init`，其余节点用 token 加入，最后把 kubeconfig 拉到 `~/.kube/k3s-lab.yaml`。k3s-selinux 没有 openEuler 的 RPM，脚本检测到 `/etc/openEuler-release` 会自动加 `INSTALL_K3S_SKIP_SELINUX_RPM=true`。要 kubeadm，按 [kubeadm 章节](kubeadm) 在这些节点上准备即可。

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
| 无法 SSH | cloud-init 没读到 seed，或公钥路径错，或用户名不对 | PVE 看 `qm cloudinit dump`；ESXi/Workstation 看 CD-ROM 是否挂载 `seed.iso`；用户名分别是 `rocky` / `ubuntu` / `openeuler` |
| openEuler 报缺少 virt-customize | 运行脚本的机器没装 libguestfs | `apt install libguestfs-tools` 或 `dnf install guestfs-tools`；或用已定制镜像 + `OPENEULER_CUSTOMIZE=0` |
| `virt-customize` 里 dnf 失败 | libguestfs 设备内访问不到 openEuler 源 | 检查宿主机 DNS/代理，或换 `OPENEULER_MIRROR` 后删除 `*-cloudinit-*.qcow2` 缓存重跑 |
| openEuler 在 VMware 上不启动 | 固件与镜像引导方式不一致 | 默认 BIOS，若镜像是 UEFI 引导就设 `ESXI_FIRMWARE=efi` / `WORKSTATION_FIRMWARE=efi` |
| Ubuntu 在 PVE 拿不到 IP | 镜像没有 qemu-guest-agent | 宿主机装 `libguestfs-tools` 后重跑，或进系统 `apt install qemu-guest-agent` |
| 没有 IP | DHCP 未分配 / 网桥错 | PVE 检查 `--net0` 的 bridge；ESXi/Workstation 检查端口组/桥接 |
| Talos 找不到 IP | 没有 guest agent | 从 DHCP 租约、PVE/ESXi 控制台或 `ip neigh` 查 MAC |
| Workstation 启动报 VMX 错 | `firmware`/磁盘格式不匹配 | 确认 Workstation 17+，`disk.vmdk` 为 monolithicSparse |
| `govc` 403/权限错 | 账号权限不足 | 用 root 或具备 VM/数据存储/网络权限的账号 |
| 静态 IP 冲突 | 地址池和 DHCP 重叠 | 在路由器排除静态段，或全部用 DHCP 保留 |

## 安全与清理

- `config/lab.env` 可能含 ESXi 密码，向导写入时设为 600 权限，已被 `.gitignore` 忽略；不要提交。
- PVE/ESXi 脚本会创建 VM 和磁盘，先在测试 datastore 跑 `--dry-run`。
- 清理：PVE `qm destroy <vmid>`；ESXi `govc vm.destroy <name>`；Workstation `vmrun stop` 后删目录。
- 实验网不要暴露到公网；Talos 的 50000 端口、K8s API 只对实验网开放。

## 本文清单文件

| 文件 | 说明 |
| --- | --- |
| `deploy.sh` | 统一入口，解析参数或进入向导 |
| `lib/wizard.sh` | 交互向导：彩色提示、默认值、写变量文件 |
| `lib/common.sh` | 日志、下载、云镜像准备（含 openEuler 定制）、IP、cloud-init seed |
| `providers/pve.sh` | PVE `qm` + cloud-init |
| `providers/esxi.sh` | ESXi `govc` + vmdk + seed ISO |
| `providers/workstation.sh` | Workstation `.vmx` + `vmrun` |
| `bootstrap/node-k3s.sh` | Rocky / Ubuntu / openEuler 上装 k3s 集群 |
| `bootstrap/rocky-k3s.sh` | 兼容入口，等价于 `SSH_USER=rocky ./node-k3s.sh` |
| `bootstrap/talos.sh` | Talos apply-config + bootstrap |
| `config/lab.env.example` | 平台、规格、IP 示例 |
| `config/.gitignore` | 忽略 `lab.env`、备份和粘贴的公钥 |
