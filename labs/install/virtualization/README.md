# 一键创建实验 VM：PVE / ESXi / VMware Workstation

支持三类 guest：

- **Linux 云镜像**：Rocky Linux 9、Ubuntu 24.04 LTS、openEuler 24.03 LTS。cloud-init 注入 SSH 公钥，建完就能 SSH。
- **Talos Linux**：raw 金属镜像，维护模式启动；用 `talosctl` 下发配置并 bootstrap。

## 支持矩阵

| 平台 | 脚本 | Linux 云镜像 | Talos | 备注 |
| --- | --- | --- | --- | --- |
| Proxmox VE | `providers/pve.sh` | 支持 qcow2 | 支持 raw | PVE 宿主机 root 执行；支持 cloud-init 静态 IP |
| VMware ESXi | `providers/esxi.sh` | 支持 qcow2→vmdk | 支持 raw→vmdk | 需要 `govc`、`qemu-img`、seed ISO 工具 |
| VMware Workstation | `providers/workstation.sh` | 支持 qcow2→vmdk | 支持 raw→vmdk | 需要 `vmrun`、`qemu-img`；默认 DHCP |

## 快速开始

```bash
cd labs/install/virtualization
./deploy.sh
```

不带参数且终端可交互时，脚本会逐项询问平台、系统、数量、规格、地址和镜像，回车即用默认值。CI 或批量执行时用参数：

```bash
cp config/lab.env.example config/lab.env
$EDITOR config/lab.env

./deploy.sh --platform pve --guest ubuntu --count 3
./deploy.sh --platform pve --guest openeuler --count 3 --ip-mode static --ip-base 192.168.2.11
./deploy.sh --platform esxi --guest ubuntu --count 3
./deploy.sh --platform workstation --guest openeuler --count 3
TALOS_VERSION=v1.14.0 ./deploy.sh --platform pve --guest talos --count 5
```

`--dry-run` 只打印命令；实际执行前先确认镜像、存储、网桥/端口组名称。

## 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--platform` | `pve` | `pve` / `esxi` / `workstation` |
| `--guest` | `rocky` | `rocky` / `ubuntu` / `openeuler` / `talos` |
| `--count` | `3` | VM 数量 |
| `--name` | `lab` | 名称前缀，VM 为 `lab-1`… |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格 |
| `--ip-mode` | `dhcp` | PVE 支持 `static`；其他平台建议 DHCP 保留 |
| `--ip-base` / `--gateway` / `--cidr` | 192.168.2.10 / .1 / 24 | 静态地址规划 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | 云镜像注入；Talos 不用 |
| `--interactive` / `-i` | off | 强制进入交互式问答 |
| `--dry-run` | off | 只打印命令 |

镜像地址可用环境变量覆盖：`ROCKY_IMAGE_URL`、`UBUNTU_IMAGE_URL`、`OPENEULER_IMAGE_URL`。openEuler 的官方镜像是 `.xz` 压缩包，脚本会解压成 qcow2。

## 建完之后

```bash
# Ubuntu
ssh ubuntu@<IP>

# openEuler
ssh openeuler@<IP>

# Rocky
ssh rocky@<IP>

# 装一个 k3s 集群（三个发行版通用）
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" SSH_USER=ubuntu ./bootstrap/node-k3s.sh
```

`bootstrap/rocky-k3s.sh` 是兼容入口，等价于 `SSH_USER=rocky ./bootstrap/node-k3s.sh`。

Talos 没有 SSH，用 `bootstrap/talos.sh` 或手工 apply：

```bash
talosctl apply-config --insecure -n <IP> --file talos-out/controlplane.yaml
talosctl bootstrap -n <first-cp> --talosconfig talos-out/talosconfig
```

## 注意

- `config/lab.env` 含 ESXi 密码，已被 `.gitignore` 忽略，不要提交。
- PVE 的 `IP_MODE=static` 通过 cloud-init 写入；ESXi/Workstation 用 DHCP 保留。
- Ubuntu / openEuler / Rocky 的 cloud 镜像默认禁用密码登录，只认注入的公钥。
- Talos 没有 SSH/guest agent；地址从 DHCP 租约或虚拟化控制台查看。
- 脚本只负责创建 VM；Kubernetes 的安装/验收仍按对应章节执行。
