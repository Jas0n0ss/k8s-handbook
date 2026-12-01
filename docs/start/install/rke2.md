# RKE2：开箱即加固的发行版

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/rke2/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/rke2)，文末「本文清单文件」一节有完整内容。
:::

RKE2（又称 RKE Government）是 SUSE Rancher 的 Kubernetes 发行版：单个二进制 + systemd 服务，内置 containerd、etcd、CNI 和 Helm 控制器，默认配置即接近 CIS 基线，可选 FIPS 构建。与 [Rancher](/platform/rancher) 配合最顺畅。

| 文件 | 说明 |
| --- | --- |
| `config-server.yaml` | 控制面配置：token、TLS SAN、Cilium、关闭自带 ingress、etcd 自动快照 |
| `config-agent.yaml` | 工作节点配置 |

## 部署 HA 集群

RKE2 需要一个**固定注册地址**（这里用 VIP `192.168.2.100`，可用 kube-vip 或外部负载均衡提供），转发 9345（节点注册）和 6443（API）端口。

1. 第一台控制面：

```bash
sudo mkdir -p /etc/rancher/rke2 && sudo cp config-server.yaml /etc/rancher/rke2/config.yaml
```

```bash
curl -sfL https://get.rke2.io | sudo sh -
```

```bash
sudo systemctl enable --now rke2-server
```

```bash
sudo journalctl -u rke2-server -f
```

2. 第 2、3 台控制面：同样的步骤，但先把 `config.yaml` 里的 `server:` 一行取消注释。

3. 工作节点：

```bash
sudo mkdir -p /etc/rancher/rke2 && sudo cp config-agent.yaml /etc/rancher/rke2/config.yaml
```

```bash
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_TYPE=agent sh -
```

```bash
sudo systemctl enable --now rke2-agent
```

## 使用

```bash
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml PATH=$PATH:/var/lib/rancher/rke2/bin
```

```bash
kubectl get nodes -o wide
```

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
