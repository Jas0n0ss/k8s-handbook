---
level: "L1 · 入门"
difficulty: "入门"
duration: "60 分钟"
prereq: "Linux、SSH、网络基础"
---

# 环境与工具

> 90% 的集群部署失败，都能在安装前避免：swap 没关、内核模块没加载、时间不同步、cgroup 驱动不一致、镜像拉不到。这一章把「装之前该做的事」一次做对，每一步都给出验证命令和预期输出。

先看节点准备的主线：

```mermaid
%% title: 节点准备与组件安装顺序
flowchart TD
  host["节点 Ubuntu 24.04"]:::cloud
  prep["节点预检<br/>swap · 模块 · 时间"]:::security
  cri["containerd<br/>SystemdCgroup=true"]:::backend
  pkg["kubeadm<br/>kubelet · kubectl"]:::backend
  mirror["hosts.toml<br/>镜像加速"]:::messagebus
  reg["registry.k8s.io"]:::external
  check["preflight.sh<br/>全部通过"]:::security
  init["kubeadm init / join"]:::backend

  host -->|"逐项预检"| prep
  prep -->|"装运行时"| cri
  cri -->|"装组件"| pkg
  pkg -->|"跑脚本"| check
  check -->|"全部 OK"| init
  cri -->|"读配置"| mirror
  mirror -.->|"拉取镜像"| reg
```

## 你将学到

- 两种实验环境的取舍：kind 与多节点虚拟机
- 节点操作系统必须完成的预检项，以及每一项为什么需要
- containerd、kubeadm、kubelet、kubectl 的正确安装顺序
- containerd 1.7 / 2.x 通用的镜像加速配置（`hosts.toml`）
- 一套可复用的节点准备与检查脚本

## 选一条路径

| 维度 | kind（本地） | 多节点虚拟机（推荐） |
| --- | --- | --- |
| 启动速度 | 1–2 分钟 | 20–40 分钟 |
| 资源占用 | 2C / 4G 起 | 4 台 × 2C / 4G |
| 能学的对象 | Pod、Deployment、Service、Ingress | 全部 |
| 能练的故障 | 有限 | 节点宕机、网络分区、磁盘满 |
| 存储 / LB | 受限 | 可完整演练 |
| 适合章节 | 开始 / 核心 | 平台 / 交付 / 生产化 |

本文以**多节点虚拟机**为主。macOS 上可用 UTM、VMware Fusion 或 OrbStack 开虚拟机；有服务器可用 Proxmox。只想先跑通对象实验，用 kind（见 [学习路线](./index#本地最快路径kind)）。

## 硬件与系统

| 项目 | 最低 | 建议 |
| --- | --- | --- |
| CPU（总数） | 6 核 | 12 核以上 |
| 内存（总数） | 12 GB | 24 GB 以上 |
| 磁盘 | 每台 40 GB | 每台 80 GB SSD |
| 系统 | Ubuntu 22.04 / 24.04 | 24.04 LTS |
| 网络 | 同一二层网段 | 固定 IP + 可访问外网 |

::: tip 为什么推荐 Ubuntu
本手册的脚本和示例以 Debian / Ubuntu 为基线。RHEL / Rocky / AlmaLinux 也可以，对应脚本见 [kubeadm 高可用](./install/kubeadm) 中的 `prepare-node.sh`。
:::

::: warning 节点必须是 cgroup v2
从 v1.35 起，kubelet 在 cgroup v1 节点上默认拒绝启动（`failCgroupV1: true`），社区已计划在后续版本移除 cgroup v1 支持。Ubuntu 22.04+、RHEL 9+ 默认就是 cgroup v2；老系统或手动改过内核参数的机器先确认：

```bash
stat -fc %T /sys/fs/cgroup/
```

输出 `cgroup2fs` 即为 v2；输出 `tmpfs` 说明还是 v1，需要升级系统或改用 cgroup v2 启动参数后再装集群。
:::

## 节点规划

全手册统一使用这一套地址（完整约定见 [实验环境约定](/appendix/lab-environment)）：

| 主机名 | IP | 角色 | 说明 |
| --- | --- | --- | --- |
| cp-1 | 192.168.2.11 | control-plane | API Server、etcd、调度器、控制器 |
| cp-2、cp-3 | 192.168.2.12–13 | control-plane | 可选，做高可用时使用 |
| worker-1 | 192.168.2.21 | worker | 业务 Pod |
| worker-2 | 192.168.2.22 | worker | 业务 Pod |
| worker-3 | 192.168.2.23 | worker | 业务 Pod / 存储实验 |
| — | 192.168.2.100 | API Server VIP | 高可用时由 kube-vip 提供 |

域名后缀统一使用 RFC 8375 为家庭和实验网络保留的 `home.arpa`，不会与公网域名冲突。

## 实验准备

所有节点上：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
```

```bash
cd k8s-handbook/labs/start/environment
```

本目录有三个文件：

| 文件 | 作用 |
| --- | --- |
| `prepare-node-ubuntu.sh` | 一次完成下文第 1–7 步 |
| `preflight.sh` | 安装集群前的检查，全部 OK 才继续 |
| `hosts.example` | 节点 `/etc/hosts` 示例 |

建议第一次按下文**逐步手动执行**，理解每一步的作用；之后的节点直接运行脚本：

```bash
sudo ./prepare-node-ubuntu.sh v1.37
```

## 第 1 步 · 主机名与解析（所有节点）

每台节点的主机名必须唯一，且彼此能解析。在 cp-1 上：

```bash
sudo hostnamectl set-hostname cp-1
```

其他节点依次设为 `worker-1`、`worker-2`……然后把地址写入每台的 `/etc/hosts`：

```bash
sudo tee -a /etc/hosts < hosts.example >/dev/null
```

验证：

```bash
getent hosts cp-1 worker-1
```

```text
192.168.2.11    cp-1.home.arpa cp-1
192.168.2.21    worker-1.home.arpa worker-1
```

kubeadm 还要求每台机器的 MAC 地址和 `product_uuid` 不同。从同一个模板克隆的虚拟机要特别检查：

```bash
sudo cat /sys/class/dmi/id/product_uuid
```

```bash
ip link show | awk '/link\/ether/ {print $2}'
```

## 第 2 步 · 关闭 swap

kubelet 默认要求关闭 swap（开启 swap 支持需要额外配置，初学阶段不建议）。临时关闭，并注释掉 `/etc/fstab` 中的 swap 行让重启后仍然生效：

```bash
sudo swapoff -a
```

```bash
sudo sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab
```

```bash
free -h | grep -i swap
```

```text
Swap:             0B          0B          0B
```

Ubuntu 22.04+ 可能还启用了 `swap.img`，上面的 `sed` 会一并注释掉。

## 第 3 步 · 加载内核模块

- `overlay`：containerd 用 overlayfs 叠加镜像层。
- `br_netfilter`：让经过 Linux 网桥的流量也经过 iptables，kube-proxy 和多数 CNI 依赖它。

```bash
cat <<'EOF' | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF
```

```bash
sudo modprobe overlay && sudo modprobe br_netfilter
```

```bash
lsmod | grep -E '^(overlay|br_netfilter)'
```

```text
br_netfilter           32768  0
overlay               212992  0
```

## 第 4 步 · 内核参数

```bash
cat <<'EOF' | sudo tee /etc/sysctl.d/99-kubernetes-cri.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
```

```bash
sudo sysctl --system >/dev/null
```

```bash
sysctl net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables
```

```text
net.ipv4.ip_forward = 1
net.bridge.bridge-nf-call-iptables = 1
```

`ip_forward=1` 让节点可以转发 Pod 之间以及 Pod 到外部的流量，没有它跨节点 Pod 通信会失败。

## 第 5 步 · 时间同步

证书校验、Token 过期、日志排序都依赖时间。节点之间偏差过大时，`kubeadm join` 会报证书尚未生效或已过期。

```bash
sudo apt-get update && sudo apt-get install -y chrony
```

```bash
sudo systemctl enable --now chrony
```

```bash
chronyc tracking | grep -E 'Leap status|System time'
```

```text
System time     : 0.000012345 seconds fast of NTP time
Leap status     : Normal
```

`Leap status: Normal` 表示已同步；`Not synchronised` 时检查 NTP 服务器是否可达（`chronyc sources -v`）。

## 第 6 步 · 防火墙与端口

实验环境可以直接关闭 ufw：

```bash
sudo ufw status
```

```bash
sudo ufw disable
```

生产环境按端口放行：

| 端口 | 组件 | 方向 |
| --- | --- | --- |
| 6443/tcp | kube-apiserver | 所有节点、管理端 → control-plane |
| 2379–2380/tcp | etcd | control-plane 之间 |
| 10250/tcp | kubelet API | control-plane → 所有节点 |
| 10257、10259/tcp | controller-manager、scheduler | 本机 |
| 8472/udp | Flannel / Cilium VXLAN | 所有节点之间 |
| 4789/udp | Calico VXLAN | 所有节点之间 |
| 179/tcp | Calico BGP | 所有节点之间 |
| 4240/tcp | Cilium 健康检查 | 所有节点之间 |
| 30000–32767/tcp | NodePort | 外部 → 所有节点 |

## 第 7 步 · 安装 containerd

使用 Docker 官方仓库的 `containerd.io` 包，版本比发行版自带的新：

```bash
sudo apt-get install -y ca-certificates curl gpg apt-transport-https
```

```bash
sudo install -m 0755 -d /etc/apt/keyrings
```

```bash
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
```

```bash
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
```

```bash
sudo apt-get update && sudo apt-get install -y containerd.io
```

### 7.1 生成配置并开启 SystemdCgroup

`containerd.io` 包自带的配置文件禁用了 CRI 插件，必须重新生成默认配置：

```bash
sudo mkdir -p /etc/containerd
```

```bash
containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
```

kubelet 默认使用 `systemd` cgroup 驱动，containerd 必须一致，否则控制面 Pod 会反复重启：

```bash
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
```

```bash
grep -n 'SystemdCgroup' /etc/containerd/config.toml
```

```text
70:            SystemdCgroup = true
```

### 7.2 启用镜像仓库配置目录

containerd 从 1.5 起推荐用 `/etc/containerd/certs.d/<仓库>/hosts.toml` 配置镜像加速和私有仓库证书，1.7 和 2.x 通用。先让 containerd 读取这个目录：

```bash
sudo sed -i -E "s#config_path = (''|\"\")#config_path = '/etc/containerd/certs.d'#" /etc/containerd/config.toml
```

```bash
grep -n 'config_path' /etc/containerd/config.toml
```

```text
76:      config_path = '/etc/containerd/certs.d'
```

### 7.3 国内网络：配置镜像加速（可选）

能直接访问 Docker Hub 和 `registry.k8s.io` 时跳过这一步。

```bash
sudo mkdir -p /etc/containerd/certs.d/docker.io /etc/containerd/certs.d/registry.k8s.io
```

```toml [/etc/containerd/certs.d/docker.io/hosts.toml]
server = "https://registry-1.docker.io"

[host."https://docker.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
```

```toml [/etc/containerd/certs.d/registry.k8s.io/hosts.toml]
server = "https://registry.k8s.io"

[host."https://k8s.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
```

`host` 是优先尝试的镜像站，失败后回退到 `server`。`hosts.toml` 修改后立即生效，不需要重启 containerd。

### 7.4 启动并验证

```bash
sudo systemctl enable containerd && sudo systemctl restart containerd
```

```bash
systemctl is-active containerd
```

```text
active
```

沙箱镜像（pause）由 containerd 配置决定，kubelet 的 `--pod-infra-container-image` 参数已不再起作用。查看当前值：

```bash
grep -nE "sandbox( |_image) =" /etc/containerd/config.toml
```

```text
58:      sandbox = 'registry.k8s.io/pause:3.10.2'
```

containerd 2.x 中它位于 `[plugins.'io.containerd.cri.v1.images'.pinned_images]`，1.7 中是 `sandbox_image`。配置了 7.3 的镜像加速后不需要修改它。

## 第 8 步 · 安装 kubeadm、kubelet、kubectl

使用 Kubernetes 官方社区仓库 `pkgs.k8s.io`，每个小版本一个仓库地址（这里是 v1.37）：

```bash
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
```

```bash
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list
```

```bash
sudo apt-get update && sudo apt-get install -y kubelet kubeadm kubectl
```

锁定版本，避免 `apt upgrade` 时意外升级（升级要按 [升级与维护](./upgrade) 的顺序进行）：

```bash
sudo apt-mark hold kubelet kubeadm kubectl
```

```bash
sudo systemctl enable --now kubelet
```

验证：

```bash
kubeadm version -o short && kubectl version --client | head -1
```

```text
v1.37.3
Client Version: v1.37.3
```

此时 kubelet 每隔几秒重启一次是正常的：它在等待 `kubeadm init` 或 `kubeadm join` 生成配置。

让 `crictl` 默认连接 containerd：

```bash
printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\ntimeout: 10\n' | sudo tee /etc/crictl.yaml
```

```bash
sudo crictl version
```

```text
Version:  0.1.0
RuntimeName:  containerd
RuntimeVersion:  v2.4.2
RuntimeApiVersion:  v1
```

## 第 9 步 · 预拉取镜像

在控制面节点上提前拉取 kubeadm 需要的镜像，可以尽早发现网络问题：

```bash
kubeadm config images list --kubernetes-version v1.37.3
```

```text
registry.k8s.io/kube-apiserver:v1.37.3
registry.k8s.io/kube-controller-manager:v1.37.3
registry.k8s.io/kube-scheduler:v1.37.3
registry.k8s.io/kube-proxy:v1.37.3
registry.k8s.io/coredns/coredns:v1.14.6
registry.k8s.io/pause:3.10.2
registry.k8s.io/etcd:3.7.0-0
```

```bash
sudo kubeadm config images pull --kubernetes-version v1.37.3
```

每个镜像输出一行 `[config/images] Pulled ...`。拉取失败时回到第 7.3 步配置镜像加速。

## 第 10 步 · 运行预检脚本

在每台节点上：

```bash
sudo ./preflight.sh
```

```text
== 系统 ==
  [OK]   swap 已关闭
  [OK]   overlay 模块
  [OK]   br_netfilter 模块
  [OK]   ip_forward=1
  [OK]   bridge-nf-call-iptables=1
  [OK]   主机名唯一且可解析
  [OK]   product_uuid 可读（每台必须不同）
  [OK]   cgroup v2（v1.35 起 kubelet 默认拒绝 cgroup v1）
== 运行时 ==
  [OK]   containerd 运行中
  [OK]   SystemdCgroup = true
  [OK]   crictl 能连上 containerd
== 组件 ==
  [OK]   kubeadm 已安装
  [OK]   kubelet 已安装
  [OK]   kubectl 已安装
  [OK]   kubelet 已 enable
== 时间 ==
  [OK]   chrony 已同步
== 网络 ==
  [OK]   能访问 registry.k8s.io（或已配置镜像加速）
全部通过
```

有任何 `[FAIL]` 都先修复，再进入 [集群部署](./cluster-install)。

## 客户端工具（管理机）

在你操作集群的笔记本或跳板机上安装：

```bash
brew install kubectl helm k9s jq yq stern
```

Linux 管理机上，kubectl 用上面第 8 步的仓库安装，Helm 用官方脚本：

```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```

| 工具 | 用途 | 是否必需 |
| --- | --- | --- |
| kubectl | 集群操作 | 必需 |
| helm | 安装平台组件 | 必需 |
| k9s | 终端 UI，快速排错 | 推荐 |
| jq / yq | 处理 JSON / YAML | 推荐 |
| stern | 多 Pod 日志聚合 | 推荐 |
| cilium CLI | 安装与排查 Cilium | 用 Cilium 时必需 |

命令补全和常用别名：

```bash
echo 'source <(kubectl completion zsh); alias k=kubectl; compdef k=kubectl' >> ~/.zshrc
```

bash 用户把 `zsh` 换成 `bash`，`compdef` 一句换成 `complete -o default -F __start_kubectl k`。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `kubeadm init` 报 swap | swap 未关闭 | 第 2 步，并确认 `/etc/fstab` 已注释 |
| kubelet 启动即退出，日志提到 cgroup v1 | 节点仍是 cgroup v1，v1.35 起默认拒绝 | 见「硬件与系统」中的 cgroup v2 检查，升级系统或切到 cgroup v2 |
| kubelet 反复重启、控制面 Pod 起不来 | cgroup 驱动不一致 | 第 7.1 步，`SystemdCgroup = true` 后重启 containerd |
| `crictl` 报 `unknown service runtime.v1.RuntimeService` | containerd 配置禁用了 CRI | 第 7.1 步重新生成默认配置 |
| `ImagePullBackOff` / 预拉取失败 | 镜像仓库不可达 | 第 7.3 步配置镜像加速 |
| join 时报证书无效 | 节点时间不同步 | 第 5 步，修好时间后重新 join |
| 节点 `NotReady` | CNI 未安装或 `br_netfilter` 缺失 | 第 3 步；安装 CNI |
| 克隆的虚拟机加入后互相冲突 | `product_uuid` 或 MAC 相同 | 重新生成虚拟机 UUID 和网卡 MAC |

## 小结

- 预检比安装更重要：swap、内核模块、sysctl、时间、cgroup 驱动，五项必须一次做对。
- containerd 的镜像加速用 `hosts.toml`，1.7 与 2.x 通用；沙箱镜像在 containerd 中配置，不在 kubelet。
- 先在每台节点跑一遍 `preflight.sh`，全部通过再执行 `kubeadm init`。

## 延伸阅读

- [kubeadm 安装准备](https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/)
- [containerd 镜像仓库配置（hosts.toml）](https://github.com/containerd/containerd/blob/main/docs/hosts.md)
- [containerd CRI 配置](https://github.com/containerd/containerd/blob/main/docs/cri/config.md)
- [Kubernetes 端口与协议](https://kubernetes.io/docs/reference/networking/ports-and-protocols/)
- 下一步：[集群部署](./cluster-install)
