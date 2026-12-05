# 一键创建实验 VM：PVE / ESXi / VMware Workstation

支持四种 guest：

- **Rocky Linux 9**：GenericCloud qcow2，cloud-init 注入 SSH 公钥，登录用户 `rocky`。
- **Ubuntu 24.04 / 26.04 LTS**：官方 cloud image，cloud-init 注入 SSH 公钥，登录用户 `ubuntu`。默认 24.04，`--release 26.04` 切换。
- **openEuler 24.03 LTS SP4**：官方 `virtual_machine_img` qcow2，先用 `virt-customize` 装 cloud-init / growpart / guest agent，再注入 SSH 公钥，登录用户 `openeuler`。
- **Talos Linux**：raw 金属镜像，维护模式启动；用 `talosctl` 下发配置并 bootstrap。

Rocky / Ubuntu / openEuler 都可以继续用 `bootstrap/rocky-k3s.sh` 装 k3s，或按 kubeadm 章节装集群。

## 支持矩阵

| 平台 | 脚本 | Rocky / Ubuntu / openEuler | Talos | 备注 |
| --- | --- | --- | --- | --- |
| Proxmox VE | `providers/pve.sh` | qcow2 导入 + PVE cloud-init 盘 | raw 导入 | 在 PVE 宿主机 root 下执行；支持静态 IP |
| VMware ESXi | `providers/esxi.sh` | qcow2→vmdk + seed ISO | raw→vmdk | 需要 `govc`、`qemu-img`、seed ISO 工具 |
| VMware Workstation | `providers/workstation.sh` | 同上 | 同上 | 需要 `vmrun`、`qemu-img`；默认 DHCP |

openEuler 额外需要 `virt-customize`（Debian / PVE：`apt install libguestfs-tools`；RHEL 系：`dnf install guestfs-tools`）。macOS 上没有 libguestfs，可在 Linux 机器上先跑一次生成镜像，再用 `OPENEULER_IMAGE_URL=file:///path/to/xxx.qcow2 OPENEULER_CUSTOMIZE=0` 复用。

## 快速开始：交互向导

```bash
cd labs/install/virtualization
./deploy.sh
```

在终端里不带参数运行就进入向导：用彩色提示逐项确认平台、系统和版本、数量、规格（默认 `2c4g`）、磁盘、网络、平台参数和 SSH 公钥。回车采用默认值，SSH 公钥默认自动读取 `~/.ssh/id_ed25519.pub`（其次 `id_ecdsa.pub`、`id_rsa.pub`），也可以输入路径、直接粘贴 `ssh-...` 公钥，或输入 `gen` 生成新密钥。

确认后结果写入 `config/lab.env`（权限 600，旧文件备份为 `lab.env.bak`），再询问是否立即创建。下次运行时它就是默认值：

```bash
./deploy.sh -i                                # 以 lab.env 为默认值重新走一遍向导
./deploy.sh --config config/lab.env -y        # 不问，直接按变量文件创建
./deploy.sh -i --platform esxi --guest ubuntu # 参数作为向导默认值
```

## 快速开始：直接传参

```bash
# Proxmox：Ubuntu 24.04，3 台 4c8g
./deploy.sh --platform pve --guest ubuntu --count 3 --size 4c8g --disk 40G

# Proxmox：openEuler 24.03 LTS SP4，静态 IP
./deploy.sh --platform pve --guest openeuler --count 3 \
  --ip-mode static --ip-base 192.168.2.11 --gateway 192.168.2.1

# Proxmox：Talos 3 控制面 + 2 工作节点
./deploy.sh --platform pve --guest talos --release v1.14.0 --count 5

# ESXi：Ubuntu 26.04
ESXI_URL=https://192.168.2.5 ESXI_USER=root ESXI_PASSWORD=... \
  ./deploy.sh --platform esxi --guest ubuntu --release 26.04 --count 3

# VMware Workstation：Rocky
./deploy.sh --platform workstation --guest rocky --count 3
```

`--dry-run` 只打印命令；实际执行前先确认镜像、存储、网桥/端口组名称。

## 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `-i` / `--interactive` | 无参数时自动 | 交互向导，结果写入变量文件 |
| `-y` / `--yes` | off | 跳过创建前确认 |
| `--config` | `config/lab.env` | 变量文件 |
| `--platform` | `pve` | `pve` / `esxi` / `workstation` |
| `--guest` | `rocky` | `rocky` / `ubuntu` / `openeuler` / `talos` |
| `--release` | 按系统 | Ubuntu `24.04`、openEuler `24.03-LTS-SP4`、Talos `v1.14.0` |
| `--count` | `3` | VM 数量 |
| `--name` | `lab` | 名称前缀，VM 为 `lab-1`… |
| `--size` | `2c4g` | 规格简写，等价于 `--cpu 2 --memory 4096` |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格；云镜像会扩容到 `--disk` |
| `--ip-mode` | `dhcp` | PVE 支持 `static`；其他平台建议 DHCP 保留 |
| `--ip-base` / `--gateway` / `--cidr` | 192.168.2.10 / .1 / 24 | 静态地址规划 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | cloud-init 注入 |
| `--user` | 按系统 | 登录用户，默认 `rocky` / `ubuntu` / `openeuler` |
| `--dry-run` | off | 只打印命令 |

镜像相关变量（写进 `config/lab.env` 或临时导出）：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `UBUNTU_RELEASE` | `24.04` | 可选 `26.04` |
| `UBUNTU_IMAGE_URL` | 官方 cloud image | 内网镜像站可覆盖 |
| `OPENEULER_VERSION` | `24.03-LTS-SP4` | 与镜像站目录名一致 |
| `OPENEULER_MIRROR` | `https://repo.openeuler.org` | 国内可换 `https://mirrors.huaweicloud.com/openeuler` |
| `OPENEULER_IMAGE_URL` | 由上面两项拼出 | 支持 `.qcow2.xz`、`.qcow2` 和 `file://` |
| `OPENEULER_CUSTOMIZE` | `1` | 镜像已带 cloud-init 时设 `0` |

## 创建之后

```bash
ssh ubuntu@<IP>            # Rocky 用 rocky@，openEuler 用 openeuler@
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" SSH_USER=ubuntu ./bootstrap/rocky-k3s.sh
```

`rocky-k3s.sh` 检测到 openEuler 时会自动设 `INSTALL_K3S_SKIP_SELINUX_RPM=true`，因为 k3s-selinux 没有 openEuler 的 RPM。

Talos：

```bash
talosctl apply-config --insecure -n <IP> --file talos-out/controlplane.yaml
talosctl bootstrap -n <first-cp> --talosconfig talos-out/talosconfig
talosctl kubeconfig --nodes <first-cp> --talosconfig talos-out/talosconfig ~/.kube/talos-lab.yaml
```

或使用 `bootstrap/talos.sh`（先生成配置，再逐台 apply、bootstrap）。Talos 默认不装 CNI，装 Cilium/Calico 后节点才会 Ready。

## 注意

- `config/lab.env` 可能含 ESXi 密码，已被 `.gitignore` 忽略，不要提交。
- PVE 的 `IP_MODE=static` 通过 cloud-init 写入；ESXi/Workstation 默认 DHCP，请在路由器按 MAC 做保留。
- Ubuntu 云镜像自带 open-vm-tools，但没有 qemu-guest-agent；PVE 上有 `virt-customize` 时脚本会补装，否则拿不到 guest IP。
- openEuler 在 ESXi / Workstation 上默认按 BIOS 引导（`ESXI_FIRMWARE` / `WORKSTATION_FIRMWARE` 可改成 `efi`），PVE 用默认 SeaBIOS。
- Talos 没有 SSH/guest agent；地址从 DHCP 租约或虚拟化控制台查看。
- 脚本只负责创建 VM；Kubernetes 的安装/验收仍按对应章节执行。
