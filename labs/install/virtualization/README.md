# 一键创建实验 VM：PVE / ESXi / VMware Workstation

支持两种 guest：

- **Rocky Linux 9**：cloud-init 镜像，自动注入 SSH 公钥；可继续用 `bootstrap/rocky-k3s.sh` 装 k3s。
- **Talos Linux**：raw 金属镜像，维护模式启动；用 `talosctl` 下发配置并 bootstrap。

## 支持矩阵

| 平台 | 脚本 | 镜像 | 备注 |
| --- | --- | --- | --- |
| Proxmox VE | `providers/pve.sh` | Rocky qcow2 / Talos raw | 在 PVE 宿主机 root 下执行；支持 cloud-init 静态 IP |
| VMware ESXi | `providers/esxi.sh` | Rocky qcow2→vmdk / Talos raw→vmdk | 需要 `govc`、`qemu-img`、seed ISO 工具 |
| VMware Workstation | `providers/workstation.sh` | 同上 | 需要 `vmrun`、`qemu-img`；默认 DHCP |

## 快速开始

```bash
cd labs/install/virtualization
cp config/lab.env.example config/lab.env
$EDITOR config/lab.env

# Proxmox：Rocky 3 台
./deploy.sh --platform pve --guest rocky --count 3

# Proxmox：Talos 3 控制面 + 2 工作节点
TALOS_VERSION=v1.14.0 ./deploy.sh --platform pve --guest talos --count 5

# ESXi
ESXI_URL=https://192.168.2.5 ESXI_USER=root ESXI_PASSWORD=... \
  ./deploy.sh --platform esxi --guest rocky --count 3

# VMware Workstation
./deploy.sh --platform workstation --guest rocky --count 3
```

`--dry-run` 只打印命令；实际执行前先确认镜像、存储、网桥/端口组名称。

## 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--platform` | `pve` | `pve` / `esxi` / `workstation` |
| `--guest` | `rocky` | `rocky` / `talos` |
| `--count` | `3` | VM 数量 |
| `--name` | `lab` | 名称前缀，VM 为 `lab-1`… |
| `--cpu` / `--memory` / `--disk` | 2 / 4096 / 20G | 单台规格 |
| `--ip-mode` | `dhcp` | PVE 支持 `static`；其他平台建议 DHCP 保留 |
| `--ip-base` / `--gateway` / `--cidr` | 192.168.2.10 / .1 / 24 | 静态地址规划 |
| `--ssh-key` | `~/.ssh/id_ed25519.pub` | Rocky cloud-init 注入 |
| `--dry-run` | off | 只打印命令 |

## Rocky 之后

```bash
ssh rocky@<IP>
# 或在控制机：
LAB_IPS="192.168.2.11 192.168.2.12 192.168.2.13" ./bootstrap/rocky-k3s.sh
```

## Talos 之后

```bash
talosctl apply-config --insecure -n <IP> --file talos-out/controlplane.yaml
talosctl bootstrap -n <first-cp> --talosconfig talos-out/talosconfig
talosctl kubeconfig --nodes <first-cp> --talosconfig talos-out/talosconfig ~/.kube/talos-lab.yaml
```

或使用 `bootstrap/talos.sh`（先生成配置，再逐台 apply、bootstrap）。Talos 默认不装 CNI，装 Cilium/Calico 后节点才会 Ready。

## 注意

- `config/lab.env` 含 ESXi 密码，已被 `.gitignore` 忽略，不要提交。
- PVE 的 `IP_MODE=static` 通过 cloud-init 写入；ESXi/Workstation 默认 DHCP，请在路由器按 MAC 做保留。
- Talos 没有 SSH/guest agent；地址从 DHCP 租约或虚拟化控制台查看。
- 脚本只负责创建 VM；Kubernetes 的安装/验收仍按对应章节执行。
