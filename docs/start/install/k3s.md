# k3s：轻量级 Kubernetes

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/k3s/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/k3s)，文末「本文清单文件」一节有完整内容。
:::

k3s 把控制面组件合并为一个不到 100MB 的二进制，512MB 内存的机器就能跑，ARM 设备（树莓派）也支持，是边缘和家用集群最常见的选择。

| 文件 | 说明 |
| --- | --- |
| `config-server.yaml` | 控制面配置：embedded etcd、关闭自带 Traefik/ServiceLB、网段、快照 |

```mermaid
%% title: k3s 高可用部署流程
flowchart LR
  subgraph L_cp["控制面"]
    s1("<b>首台 server</b><br/>cluster-init:<br/>true"):::backend
    e[("<b>embedded etcd</b><br/>3 成员")]:::database
    s2("<b>其余 server</b><br/>server: VIP"):::backend
  end
  subgraph L_wk["工作节点"]
    agent("<b>k3s agent</b><br/>K3S_URL + TOKEN"):::messagebus
    ver("<b>验收</b><br/>Ready + CoreDNS"):::frontend
  end
  s1 --> e
  e --> s2
  s2 --> agent
  agent --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + N 工作节点；控制面 2C/2G 起即可 |
| 系统 | 支持 systemd 的 Linux；ARM（树莓派）也可 |
| 网络 | 节点互通；放行 6443、8472（VXLAN）、10250 |
| 时间 | 所有节点时间同步，主机名唯一 |
| 注册地址 | 实验可先用 cp-1 的 IP，生产用 VIP 或负载均衡 |

## 单节点（最快体验）

```bash
curl -sfL https://get.k3s.io | sh -
```

```bash
sudo k3s kubectl get nodes
```

预期输出一行 `Ready`，版本形如 `v1.37.x+k3s1`。这条命令会把 k3s 装成 systemd 服务，适合先在笔记本或树莓派上体验。

## 高可用：3 台控制面（embedded etcd）

VIP `192.168.2.100` 可以先用第一台的 IP 代替，之后再用 kube-vip 提供。用第一台 IP 时，记得把下面配置里的 `192.168.2.100` 一起替换掉。

### 0. 获取本文清单（所有控制面节点）

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/k3s
```

### 1. 第一台控制面（cp-1）

```bash
sudo mkdir -p /etc/rancher/k3s && sudo cp config-server.yaml /etc/rancher/k3s/config.yaml
```

`config-server.yaml` 里保留 `cluster-init: true`（表示第一台初始化 embedded etcd），并确认 token 和网段：

```yaml
cluster-init: true
token: ChangeMe-k3s-cluster-token
tls-san:
  - 192.168.2.100
cluster-cidr: 10.244.0.0/16
service-cidr: 10.96.0.0/12
```

安装：

```bash
curl -sfL https://get.k3s.io | sh -s - server
```

```bash
sudo systemctl status k3s --no-pager
```

服务为 `active (running)` 即启动成功。后面的节点都用 `config.yaml` 里你写的这个 token 加入。

### 2. 第 2、3 台控制面

复制同一份配置，做两处修改：

- 删除 `cluster-init: true`
- 取消 `server:` 的注释，指向固定注册地址

```yaml
server: https://192.168.2.100:6443
token: ChangeMe-k3s-cluster-token
```

然后执行同样的安装命令：

```bash
curl -sfL https://get.k3s.io | sh -s - server
```

### 3. 工作节点

```bash
curl -sfL https://get.k3s.io | K3S_URL=https://192.168.2.100:6443 K3S_TOKEN=ChangeMe-k3s-cluster-token sh -
```

`K3S_TOKEN` 必须和前面 `config.yaml` 里的 `token` 一致，否则节点会反复注册失败。

### 4. 验收

在任意控制面节点把 kubeconfig 放到默认位置（k3s 自带 `kubectl`，已在 PATH 里）：

```bash
mkdir -p ~/.kube && sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config
```

```bash
kubectl get nodes
```

预期 5 台节点全部 `Ready`：

```text
NAME       STATUS   ROLES                  AGE   VERSION
cp-1       Ready    control-plane,master   9m    v1.37.x+k3s1
cp-2       Ready    control-plane,master   7m    v1.37.x+k3s1
cp-3       Ready    control-plane,master   7m    v1.37.x+k3s1
worker-1   Ready    <none>                 5m    v1.37.x+k3s1
worker-2   Ready    <none>                 5m    v1.37.x+k3s1
```

```bash
kubectl get pod -A
```

预期 `coredns`、`local-path-provisioner`、`metrics-server` 等 Running；因为配置里关闭了 Traefik 和 ServiceLB，不会看到这两个组件。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `systemctl status k3s` 失败 | 端口被占用或配置写错 | `journalctl -u k3s -n 100` 看第一条错误 |
| 第 2 台起不来 | 忘了删 `cluster-init`，或 `server:` 没填 | 改成加入模式后重启 `k3s` |
| 工作节点一直注册失败 | `K3S_TOKEN` 不一致 | 和 `config.yaml` 里的 `token` 核对后重试 |
| 节点 `NotReady` | CNI 初始化失败 | `journalctl -u k3s` 搜 `cni`，确认 8472 端口未被防火墙拦截 |
| `kubectl` 连的是 127.0.0.1 | kubeconfig 没改 server | 把 `server:` 改成 VIP 或控制面地址 |

## 从其他机器访问

把 `~/.kube/config` 拷到工作机后，把里面的 `server: https://127.0.0.1:6443` 改成 VIP（或任一控制面 IP）。

## 关闭自带组件的原因

| 组件 | k3s 默认 | 本仓库替代 |
| --- | --- | --- |
| Traefik | 自带一个 Traefik | [network/traefik](/platform/traefik)，版本和配置自己掌控 |
| ServiceLB（Klipper） | 用节点 IP 充当 LoadBalancer | [MetalLB](/platform/metallb)，独立 IP 池 |
| local-path-provisioner | 保留 | 与 [storage/local-path-storage](/platform/local-path) 相同 |

## 运维要点

| 操作 | 方法 |
| --- | --- |
| etcd 快照 | 自动保存在 `/var/lib/rancher/k3s/server/db/snapshots`；手动 `k3s etcd-snapshot save` |
| 升级 | 用 `INSTALL_K3S_VERSION=<版本>` 重跑安装脚本，或部署 system-upgrade-controller |
| 卸载 | 控制面 `/usr/local/bin/k3s-uninstall.sh`，工作节点 `/usr/local/bin/k3s-agent-uninstall.sh` |
| Velero 文件备份 | k3s 的 kubelet 目录默认也是 `/var/lib/kubelet`，无需修改 node-agent 配置 |

官方文档：https://docs.k3s.io

## 本文清单文件

以下文件位于仓库的 [`labs/install/k3s/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/k3s)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/k3s
```

::: details config-server.yaml

````yaml [config-server.yaml]
# /etc/rancher/k3s/config.yaml —— 控制面节点（embedded etcd 高可用）
# 第一台：保留 cluster-init；第 2、3 台：删除 cluster-init，加上 server 一行。
cluster-init: true
# server: https://192.168.2.100:6443
token: ChangeMe-k3s-cluster-token

tls-san:
  - 192.168.2.100
  - k8s-api.home.arpa

# 使用本仓库的 Traefik 和 MetalLB，关闭 k3s 自带的同类组件
disable:
  - traefik
  - servicelb

# 与本仓库其他文档一致的网段
cluster-cidr: 10.244.0.0/16
service-cidr: 10.96.0.0/12

etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 20

write-kubeconfig-mode: "0600"
````

:::
