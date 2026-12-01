# Talos Linux：不可变的 Kubernetes 操作系统

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/talos/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/talos)，文末「本文清单文件」一节有完整内容。
:::

Talos 是只为运行 Kubernetes 设计的 Linux：没有 SSH、没有 shell、没有包管理器，系统盘只读，所有配置通过一份 YAML 和 gRPC API（`talosctl`）管理。好处是节点之间完全一致、攻击面小、升级是原子的整镜像替换。

| 文件 | 说明 |
| --- | --- |
| `cluster-patch.yaml` | 所有节点：网段、不装默认 CNI、关闭 kube-proxy（交给 Cilium） |
| `vip-patch.yaml` | 控制面节点：内置 Layer 2 VIP `192.168.2.100` |

```mermaid
%% title: Talos 部署流程
flowchart LR
  subgraph L_boot["引导"]
    iso("<b>启动 ISO</b><br/>维护模式 + DHCP"):::external
  end
  subgraph L_cp["控制面"]
    gen("<b>生成配置</b><br/>talosctl gen<br/>config"):::security
    ap("<b>apply-config</b><br/>controlplane.yaml"):::backend
    boot1[("<b>bootstrap etcd</b><br/>只执行一次")]:::database
  end
  subgraph L_wk["工作节点"]
    kc("<b>kubeconfig +<br/>CNI</b><br/>Cilium"):::cloud
    ver("<b>验收</b><br/>talosctl health"):::frontend
  end
  iso --> gen
  gen --> ap
  ap --> boot1
  boot1 --> kc
  kc --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + N 工作节点；Talos 会独占整块系统盘 |
| 启动方式 | 用 ISO 或 PXE 启动，节点能从 DHCP 拿到地址 |
| 工具 | 控制机安装 `talosctl`，能访问节点的 50000 端口 |
| 地址 | 一个 VIP 作为 API Server 入口，本文用 `192.168.2.100` |
| 网络 | `cluster-patch.yaml` 的网段与 CNI 一致；`vip-patch.yaml` 的网卡名要写对 |
| 版本 | ISO 与 `talosctl` 用同一个版本，例如都用 v1.14.x |

## 部署步骤

### 1. 启动节点

以下命令都在你的**工作机**（笔记本或跳板机）上执行，Talos 节点本身没有 SSH，也没有 shell。

1. 在 DHCP 服务器（通常是路由器）上按 MAC 地址做地址保留：cp-1～cp-3 固定为 `192.168.2.11`～`.13`，worker-1、worker-2 固定为 `.21`、`.22`，并把主机名一起设好。Talos 默认用 DHCP 下发的主机名；不设的话，节点名会是 `talos-xxx-xxx` 这样的随机名字。
2. 从 [Image Factory](https://factory.talos.dev) 下载 ISO（v1.14.x），用它启动所有节点。节点进入维护模式，控制台上会显示它拿到的 IP，核对是否和第 1 步一致。
3. 在工作机上获取本文清单：

   ```bash
   git clone https://github.com/Jas0n0ss/k8s-handbook.git
   cd k8s-handbook/labs/install/talos
   ```

### 2. 生成配置

```bash
brew install siderolabs/tap/talosctl
```

```bash
talosctl gen config homelab https://192.168.2.100:6443 --config-patch @cluster-patch.yaml --config-patch-control-plane @vip-patch.yaml
```

生成三个文件：

| 文件 | 用途 |
| --- | --- |
| `controlplane.yaml` | 控制面节点配置，包含集群密钥 |
| `worker.yaml` | 工作节点配置 |
| `talosconfig` | `talosctl` 的连接凭据 |

前两个文件包含集群密钥，不要提交到 Git。

### 3. 下发配置

```bash
talosctl apply-config --insecure -n 192.168.2.11 --file controlplane.yaml
```

对 `192.168.2.12`、`192.168.2.13` 重复；工作节点用 `worker.yaml`。`--insecure` 只用于节点还没有配置、没有可信证书的阶段。

### 4. 引导 etcd

先让 `talosctl` 记住控制面地址：

```bash
export TALOSCONFIG=$PWD/talosconfig
```

```bash
talosctl config endpoint 192.168.2.11 192.168.2.12 192.168.2.13
```

```bash
talosctl bootstrap -n 192.168.2.11
```

**只在一台控制面执行一次**。重复执行不会“再引导一次”，只会让 etcd 状态更难恢复。

### 5. 取 kubeconfig 并安装 CNI

`talosctl kubeconfig` 会把集群凭据合并进工作机的 `~/.kube/config`，并切换到这个集群，之后直接用 `kubectl` 即可：

```bash
talosctl kubeconfig -n 192.168.2.11
kubectl config current-context
```

在工作机上装 Cilium（需要先装好 Helm）：

```bash
helm repo add cilium https://helm.cilium.io/ && helm repo update
```

```bash
helm install cilium cilium/cilium -n kube-system --set ipam.mode=kubernetes --set kubeProxyReplacement=true --set k8sServiceHost=localhost --set k8sServicePort=7445 --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" --set cgroup.autoMount.enabled=false --set cgroup.hostRoot=/sys/fs/cgroup
```

`localhost:7445` 是 Talos 内置的 KubePrism（节点本地的 API Server 负载均衡）。Cilium 参数以 [Talos 官方 Cilium 指南](https://docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium) 为准。

### 6. 验收

```bash
kubectl get nodes
```

预期 5 台节点全部 `Ready`（节点名来自第 1 步 DHCP 下发的主机名）：

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   8m    v1.37.x
cp-2       Ready    control-plane   7m    v1.37.x
cp-3       Ready    control-plane   7m    v1.37.x
worker-1   Ready    <none>          5m    v1.37.x
worker-2   Ready    <none>          5m    v1.37.x
```

```bash
talosctl health -n 192.168.2.11
```

预期输出 `healthy` 或全部检查通过。想看节点内部状态：

```bash
talosctl dashboard -n 192.168.2.11
```

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `apply-config` 报证书错误 | 节点已配置过，不能再加 `--insecure` | 去掉 `--insecure`，用 `talosconfig` 连接 |
| etcd 一直不 ready | bootstrap 执行了多次，或控制面配置没下发全 | 三台控制面都应用配置后，只用一台 bootstrap |
| VIP 不通 | `vip-patch.yaml` 的网卡名写错 | `talosctl get links -n <IP> --insecure` 看实际网卡 |
| 节点 `NotReady` | CNI 没装或 Cilium 参数不对 | 先确认 `kubeProxyReplacement`、`kubePrism` 参数 |
| 想改机器配置 | 直接改文件不会被系统读取 | 用 `talosctl patch mc` 或 `talosctl edit machineconfig` |

## 日常操作

| 操作 | 命令 |
| --- | --- |
| 看服务日志 | `talosctl logs kubelet -n 192.168.2.21` |
| 修改配置 | `talosctl edit machineconfig -n <IP>` 或 `talosctl patch mc -n <IP> --patch @patch.yaml` |
| 升级 Talos | `talosctl upgrade -n <IP> --image <installer 镜像>`，逐台进行 |
| 升级 Kubernetes | `talosctl upgrade-k8s -n 192.168.2.11 --to <版本>` |
| etcd 快照 | `talosctl etcd snapshot db.snapshot -n 192.168.2.11` |

## 与传统发行版的区别

| 传统 Linux + kubeadm | Talos |
| --- | --- |
| SSH 上去改文件、装包 | 只能通过 API 修改声明式配置 |
| 每台机器可能逐渐不一致 | 配置即全部状态，可重复生成 |
| OS 与 Kubernetes 分开升级 | 两者都由 `talosctl` 管理，原子替换 |
| 排障可以随意装工具 | 需要用 `talosctl` 或调试 Pod，排障方式要重新学习 |

官方文档：https://docs.siderolabs.com/talos/

## 本文清单文件

以下文件位于仓库的 [`labs/install/talos/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/talos)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/talos
```

::: details cluster-patch.yaml

````yaml [cluster-patch.yaml]
# 所有节点共用的补丁：网段与本仓库一致；不安装默认 CNI（Flannel），改装 Cilium。
cluster:
  network:
    podSubnets:
      - 10.244.0.0/16
    serviceSubnets:
      - 10.96.0.0/12
    cni:
      name: none
  proxy:
    disabled: true   # 由 Cilium 的 kube-proxy 替代功能接管
````

:::

::: details vip-patch.yaml

````yaml [vip-patch.yaml]
# 控制面节点补丁：用 Talos 内置的 Layer 2 VIP 为 API Server 提供高可用地址。
# link 改成节点的实际网卡名（talosctl get links -n <IP> --insecure 查看）。
apiVersion: v1alpha1
kind: Layer2VIPConfig
name: 192.168.2.100
link: eth0
````

:::
