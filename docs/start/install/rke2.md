# RKE2：开箱即加固的发行版

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/rke2/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/rke2)，文末「本文清单文件」一节有完整内容。
:::

RKE2（又称 RKE Government）是 SUSE Rancher 的 Kubernetes 发行版：单个二进制 + systemd 服务，内置 containerd、etcd、CNI 和 Helm 控制器，默认配置即接近 CIS 基线，可选 FIPS 构建。与 [Rancher](/platform/rancher) 配合最顺畅。

| 文件 | 说明 |
| --- | --- |
| `config-server.yaml` | 控制面配置：token、TLS SAN、Cilium、关闭自带 ingress、etcd 自动快照 |
| `config-agent.yaml` | 工作节点配置 |

```mermaid
%% title: RKE2 高可用部署流程
flowchart LR
  subgraph L_lb["固定注册地址"]
    vip("<b>VIP :9345 /<br/>:6443</b><br/>kube-vip 或外部LB"):::security
  end
  subgraph L_cp["控制面"]
    s1("<b>首台 server</b><br/>生成 token"):::backend
    s2("<b>其余 server</b><br/>server: VIP"):::backend
  end
  subgraph L_wk["工作节点"]
    agent("<b>rke2-agent</b><br/>token + server"):::messagebus
    ver("<b>验收</b><br/>Ready + CoreDNS"):::frontend
  end
  vip -- "注册地址" --> s1
  s1 -- "加入" --> s2
  s2 -- "注册" --> agent
  agent --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + N 工作节点；控制面 2C/4G 起 |
| 系统 | Ubuntu 22.04/24.04、Rocky/Alma 9 等 systemd 发行版 |
| 注册地址 | 一个固定 IP 或域名，转发 9345（节点注册）和 6443（API） |
| 端口 | 控制面放行 6443、9345、2379、2380、10250、8472（VXLAN）；工作节点放行 10250、8472 |
| 时间 | 所有节点 chrony 同步，主机名唯一 |
| 版本 | 需要固定版本时设置 `INSTALL_RKE2_VERSION`，否则脚本装最新 stable |

RKE2 需要一个**固定注册地址**，所有节点都通过它加入集群。实验环境可以先用 cp-1 的 IP `192.168.2.11` 代替 VIP；生产环境用 keepalived + nginx/haproxy、云负载均衡或 kube-vip 提供 `192.168.2.100`。这个地址必须写进 `tls-san`（API Server 证书里允许的访问地址列表，即 SAN），否则证书校验会失败。**如果暂时用 cp-1 的 IP 代替 VIP，就把下面所有 `192.168.2.100` 换成 `192.168.2.11`。**

## 部署步骤

### 0. 获取本文清单（所有节点）

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/rke2
```

后面的 `cp config-*.yaml` 都在这个目录里执行。

### 1. 第一台控制面（cp-1）

```bash
sudo mkdir -p /etc/rancher/rke2 && sudo cp config-server.yaml /etc/rancher/rke2/config.yaml
```

编辑 `/etc/rancher/rke2/config.yaml`，至少确认三项：

```yaml
token: ChangeMe-rke2-cluster-token   # 所有节点必须一致
tls-san:
  - 192.168.2.100                    # 或你实际使用的注册地址
cni: cilium
```

安装并启动：

```bash
curl -sfL https://get.rke2.io | sudo sh -
```

```bash
sudo systemctl enable --now rke2-server
```

```bash
sudo journalctl -u rke2-server -f
```

看到 `rke2-server` 持续输出、没有反复重启即可。首次启动要生成证书、拉起 etcd 和静态 Pod，通常需要 1–2 分钟。

### 2. 第 2、3 台控制面

复制同一份 `config-server.yaml`，取消 `server:` 的注释并指向固定注册地址：

```yaml
server: https://192.168.2.100:9345
```

然后执行同样的安装和启动命令：

```bash
curl -sfL https://get.rke2.io | sudo sh -
sudo systemctl enable --now rke2-server
```

### 3. 工作节点

```bash
sudo mkdir -p /etc/rancher/rke2 && sudo cp config-agent.yaml /etc/rancher/rke2/config.yaml
```

`config-agent.yaml` 里同样要写 `server: https://192.168.2.100:9345` 和与集群一致的 `token`。然后：

```bash
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_TYPE=agent sh -
```

```bash
sudo systemctl enable --now rke2-agent
```

### 4. 验收

在任意控制面节点。RKE2 生成的 kubeconfig 只有 root 能读，先复制一份给当前用户：

```bash
mkdir -p ~/.kube && sudo cp /etc/rancher/rke2/rke2.yaml ~/.kube/config && sudo chown $(id -u):$(id -g) ~/.kube/config
export PATH=$PATH:/var/lib/rancher/rke2/bin   # RKE2 自带的 kubectl 在这里
```

```bash
kubectl get nodes
```

预期 5 台节点全部 `Ready`，控制面 `ROLES` 为 `control-plane,etcd,master`：

```text
NAME       STATUS   ROLES                       AGE   VERSION
cp-1       Ready    control-plane,etcd,master   8m    v1.37.x+rke2r1
cp-2       Ready    control-plane,etcd,master   6m    v1.37.x+rke2r1
cp-3       Ready    control-plane,etcd,master   6m    v1.37.x+rke2r1
worker-1   Ready    <none>                      4m    v1.37.x+rke2r1
worker-2   Ready    <none>                      4m    v1.37.x+rke2r1
```

```bash
kubectl -n kube-system get pod
```

预期 `cilium`、`coredns`、`etcd`、`kube-apiserver` 等全部 Running。RKE2 的组件以静态 Pod 运行，`kubectl get pod` 里能看到真实的上游组件名。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 第 2 台卡在 `Waiting for server` | 9345 不通，或 `server:` 地址写错 | 在节点上 `curl -k https://192.168.2.100:9345/ping` 验证 |
| `x509: certificate is valid for ...` | `tls-san` 没有包含访问地址 | 补上 VIP/域名后重启 `rke2-server` |
| 节点加入后又掉线 | `token` 不一致 | 所有节点使用同一个 token，改完重启服务 |
| 3 台控制面坏了 2 台，集群不可用 | etcd 丢失多数派（3 台至少要 2 台在线） | 从 etcd 快照恢复，见下方「运维要点」 |
| 想换 CNI 或关闭自带 ingress | 安装后再改成本高 | 在第 1 台安装前就改好 `config.yaml` |

## 运维要点

| 操作 | 方法 |
| --- | --- |
| etcd 快照 | 按 `etcd-snapshot-schedule-cron` 自动保存到 `/var/lib/rancher/rke2/server/db/snapshots`；手动：`rke2 etcd-snapshot save` |
| 从快照恢复 | 停止所有 server，在一台上 `rke2 server --cluster-reset --cluster-reset-restore-path=<快照>`，其余节点清空数据后重新加入 |
| 升级 | 逐台用 `INSTALL_RKE2_VERSION=<版本>` 重跑安装脚本并重启服务；或部署 system-upgrade-controller 自动滚动 |
| 自定义内置组件 | 在 `/var/lib/rancher/rke2/server/manifests/` 放 `HelmChartConfig` 覆盖 chart values |

## 与 k3s 的区别

| | RKE2 | k3s |
| --- | --- | --- |
| 定位 | 数据中心、合规 | 边缘、资源受限 |
| 数据存储 | 只用 etcd | etcd 或 SQLite / 外部数据库 |
| 控制面组件 | 以静态 Pod 运行，与上游一致 | 合并在一个进程里 |
| 安全基线 | 默认接近 CIS，支持 FIPS | 需要自行加固 |

官方文档：https://docs.rke2.io

## 本文清单文件

以下文件位于仓库的 [`labs/install/rke2/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/rke2)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/rke2
```

::: details config-agent.yaml

````yaml [config-agent.yaml]
# /etc/rancher/rke2/config.yaml —— 工作节点
server: https://192.168.2.100:9345
token: ChangeMe-rke2-cluster-token
````

:::

::: details config-server.yaml

````yaml [config-server.yaml]
# /etc/rancher/rke2/config.yaml —— 控制面节点
# 第一台控制面不写 server；其余控制面加上 server 一行。

# server: https://192.168.2.100:9345   # 第 2、3 台控制面取消注释
token: ChangeMe-rke2-cluster-token      # 所有节点相同，部署前修改

# 固定注册地址（VIP 或负载均衡），证书里要包含它
tls-san:
  - 192.168.2.100
  - k8s-api.home.arpa

cni: cilium

# 入口用本仓库的 Traefik，不部署 RKE2 自带的 ingress
ingress-controller: none

# 按 CIS 基线加固（需要先按官方文档创建 etcd 用户和内核参数）
# profile: cis

# etcd 自动快照：每 6 小时一次，保留 20 份
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 20

write-kubeconfig-mode: "0600"
````

:::
