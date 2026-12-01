# kubeasz：用 Ansible 一键部署高可用集群

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/kubeasz/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubeasz)，文末「本文清单文件」一节有完整内容。
:::

kubeasz 是国内维护的 Ansible 部署工具：用二进制方式安装 Kubernetes，提供中文文档、国内镜像源和离线安装包。它和 [Kubespray](/start/install/kubespray) 是同类工具，但把「下载依赖、创建集群、扩容、升级、备份」收进了 `ezdown` 和 `ezctl` 两个脚本，第一次部署的人不用先学一整套 playbook。

本文按 3 控制面（etcd 同机）+ 2 工作节点部署，地址沿用 [实验环境约定](/appendix/lab-environment)。

<ArchifyDiagram name="start-install-kubeasz-m1" title="kubeasz 部署流程" />

| 文件 | 说明 |
| --- | --- |
| `hosts` | 集群清单：3 控制面 + 2 工作节点、网段、CNI |
| `config-overrides.yml` | 需要修改的 `config.yml` 字段 |

## 适合谁

| | kubeasz | Kubespray |
| --- | --- | --- |
| 文档 | 中文 | 英文 |
| 网络 | 国内镜像、离线包 | 需要能访问外网或自建镜像 |
| 上手 | `ezdown` + `ezctl` 两个命令 | 需要先理解 Ansible playbook |
| 定制 | 改 `hosts` / `config.yml` | 改 inventory / group_vars |

想先理解 Kubernetes 每个组件怎么装，仍然建议先做一遍 [kubeadm](/start/install/kubeadm)；kubeasz 负责把重复工作自动化。

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + N 工作节点；控制面 2C/4G 起，工作节点 2C/4G 起 |
| 最少节点 | 本文示例 5 台；只有 3 台时，把 cp-1～cp-3 同时写进 `[kube_node]`（这样控制面不会被 cordon），兼跑工作负载 |
| 系统 | Ubuntu 22.04/24.04、Debian 12、Rocky/Alma 8–9 等 systemd 发行版 |
| 部署节点 | 复用 cp-1，能 SSH 免密登录所有节点（包括自己） |
| 网络 | 所有节点互通；Pod / Service 网段不与物理网络重叠 |
| 状态 | **干净系统**，不要用装过 kubeadm 或其他发行版的机器 |
| 版本 | kubeasz 3.7.0 对应 Kubernetes 1.36；本仓库其他章节用 1.37，学习时以 kubeasz 支持的版本为准 |

> kubeasz 的版本和 Kubernetes 版本是绑定的。用 3.7.0 就装 1.36，不要手动把 `K8S_VER` 改成 1.37 —— 对应的二进制没有下载，安装会在 04 步失败。

## 步骤 1 · 准备节点

动手之前，先在每台节点完成两件事（可以在创建虚拟机时或用控制台做）：安装 Python 3（`apt install -y python3`）；允许 root 用密钥登录（`/etc/ssh/sshd_config` 设置 `PermitRootLogin prohibit-password`，改完 `systemctl restart sshd`）。kubeasz 默认用 root 跑 Ansible。

下面命令都在 **cp-1** 上以 root 执行（`sudo -i`）。

先确认主机名唯一、时间已同步：

```bash
for ip in 192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22; do
  echo "== $ip"; ssh root@$ip 'hostname; timedatectl | grep -i synchronized'
done
```

预期输出：每台主机名不同，最后一行是 `System clock synchronized: yes`。

配置免密登录：

```bash
for ip in 192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22; do
  ssh-copy-id root@$ip
done
```

再做一次免密检查，全部返回 `ok` 才继续：

```bash
for ip in 192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22; do
  ssh -o BatchMode=yes root@$ip true && echo "$ip ok"
done
```

kubeasz 的 `01 prepare` 会自动关闭 swap、加载内核模块、配置时间同步；但「干净系统 + 免密 + 时间同步」这三件事必须提前做好，否则后面每一步都会失败。

## 步骤 2 · 下载 kubeasz

```bash
export release=3.7.0
wget https://github.com/easzlab/kubeasz/releases/download/${release}/ezdown
chmod +x ./ezdown
```

```bash
./ezdown -D
```

国内环境用默认命令；海外或下载慢时加 `-m standard`：

```bash
./ezdown -D -m standard
```

`ezdown -D` 会把 kubeasz 代码、kubectl/kubeadm/etcd 等二进制、容器镜像放到 `/etc/kubeasz`。本文用 Cilium，再补一次 Cilium 镜像：

```bash
./ezdown -X cilium
```

只装默认的 Calico 时不需要这行。完全离线安装时，在能联网的机器上加 `./ezdown -P` 下载系统包，再把 `/etc/kubeasz` 整个目录带到目标环境。验证：

```bash
ls /etc/kubeasz/bin
```

预期能看到这些文件：

```text
etcd
kube-apiserver
kube-controller-manager
kube-scheduler
kubectl
kubelet
```

## 步骤 3 · 启动容器并创建集群

```bash
./ezdown -S
```

```bash
docker exec -it kubeasz ezctl new k8s-01
```

预期输出：

```text
DEBUG generate custom cluster files in /etc/kubeasz/clusters/k8s-01
INFO next steps 1: to config '/etc/kubeasz/clusters/k8s-01/hosts'
INFO next steps 2: to config '/etc/kubeasz/clusters/k8s-01/config.yml'
```

`ezctl new` 只生成配置，不会装任何东西。生成的 `hosts` 和 `config.yml` 就是这台集群的全部声明。后面的 `ezctl` 都在容器里执行，可以加个别名少打一截：

```bash
echo "alias dk='docker exec -it kubeasz'" >> ~/.bashrc && source ~/.bashrc
```

## 步骤 4 · 修改 hosts

在 cp-1 宿主机上编辑（`/etc/kubeasz` 会挂载进容器，改完立即生效）：

```bash
vi /etc/kubeasz/clusters/k8s-01/hosts
```

把三个节点组改成你的地址（完整文件见 [`labs/install/kubeasz/hosts`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/install/kubeasz/hosts)）：

```ini
[etcd]
192.168.2.11
192.168.2.12
192.168.2.13

[kube_master]
192.168.2.11 k8s_nodename='cp-1'
192.168.2.12 k8s_nodename='cp-2'
192.168.2.13 k8s_nodename='cp-3'

[kube_node]
192.168.2.21 k8s_nodename='worker-1'
192.168.2.22 k8s_nodename='worker-2'

[all:vars]
SECURE_PORT="6443"
CONTAINER_RUNTIME="containerd"
CLUSTER_NETWORK="cilium"
PROXY_MODE="ipvs"
SERVICE_CIDR="10.96.0.0/12"
CLUSTER_CIDR="10.244.0.0/16"
NODE_PORT_RANGE="30000-32767"
CLUSTER_DNS_DOMAIN="cluster.local"
ansible_python_interpreter=/usr/bin/python3
```

四个容易填错的地方：

- `[etcd]` 成员数必须是 1、3、5…；高可用至少 3 个，可以和 `[kube_master]` 同机。
- `[kube_master]` 至少 2 台，kubeasz 才能在节点上起本地负载均衡（kube-lb）。
- `k8s_nodename` 必须唯一，只能用小写字母、数字、`-` 和 `.`。
- `SERVICE_CIDR` / `CLUSTER_CIDR` 不能和节点网段 `192.168.2.0/24` 重叠，并且要和 CNI 的配置一致。

::: tip 关于 VIP
kubeasz 默认在每个节点上运行 kube-lb（本地 nginx），把请求转发到所有 apiserver，**不需要提前准备 VIP**。`MASTER_CERT_HOSTS` 里的 `192.168.2.100` 是给以后从集群外访问预留的地址，写进证书不代表它已经存在。

确实需要外部 VIP 时，在 `hosts` 里配置 `[ex_lb]`（`EX_APISERVER_VIP`、`EX_APISERVER_PORT`），由外部负载均衡提供；本文不展开。
:::

## 步骤 5 · 修改 config.yml

同样在 cp-1 宿主机上编辑：

```bash
vi /etc/kubeasz/clusters/k8s-01/config.yml
```

只需要动这几项，其余保持默认：

| 字段 | 改成 | 原因 |
| --- | --- | --- |
| `CLUSTER_NAME` | `k8s-01` | kubeconfig 的 context 名 |
| `MASTER_CERT_HOSTS` | VIP、域名、节点 IP | 证书要包含以后访问 API 的地址 |
| `ENABLE_MIRROR_REGISTRY` | `true` | 国内拉镜像加速 |
| `KUBELET_ROOT_DIR` | `/var/lib/kubelet` | 与 [Velero](/platform/velero) 的默认路径一致 |
| `dns_install` / `metricsserver_install` | `yes` | 安装 CoreDNS 和 metrics-server |

```yaml
CLUSTER_NAME: "k8s-01"

MASTER_CERT_HOSTS:
  - "192.168.2.100"   # 预留：以后用外部 LB 时使用
  - "k8s-api.home.arpa"
  - "192.168.2.11"

ENABLE_MIRROR_REGISTRY: true
KUBELET_ROOT_DIR: "/var/lib/kubelet"

dns_install: "yes"
metricsserver_install: "yes"
```

`K8S_VER` 保持 `ezctl new` 生成的值，不要手改。

## 步骤 6 · 安装

一键安装：

```bash
dk ezctl setup k8s-01 all
```

它等价于依次执行 01–07。第一次建议分开跑，每步看结果：

| 步骤 | 安装内容 | 完成后验证 |
| --- | --- | --- |
| `01 prepare` | 系统参数、证书、kubeconfig、kubectl | `ls /etc/kubernetes/ssl/ca.pem` |
| `02 etcd` | 3 节点 etcd 集群 | `systemctl is-active etcd`（每台 etcd 节点） |
| `03 container-runtime` | containerd | `systemctl is-active containerd` |
| `04 kube-master` | apiserver、controller-manager、scheduler、kube-lb、控制面 kubelet | `kubectl get node` 出现 3 台控制面（`NotReady`） |
| `05 kube-node` | kubelet、kube-proxy | `kubectl get node` 出现 5 台节点（等 CNI 才 Ready） |
| `06 network` | Cilium | `kubectl -n kube-system get pod` 中网络组件 Running |
| `07 cluster-addon` | CoreDNS、metrics-server | `kubectl -n kube-system get pod` 全部 Running |

```bash
dk ezctl setup k8s-01 01
dk ezctl setup k8s-01 02
# … 直到 07
```

每一步的 Ansible 收尾应该是 `failed=0`：

```text
PLAY RECAP ****************************************************************
192.168.2.11 : ok=42 changed=12 unreachable=0 failed=0 skipped=8 rescued=0 ignored=0
```

某一步失败时，修好之后重跑同一步即可，不用从头开始。

## 步骤 7 · 验收

在 cp-1 宿主机执行（`01 prepare` 已生成 `~/.kube/config`）：

```bash
kubectl get node -o wide
```

预期输出：

```text
NAME       STATUS                     ROLES    AGE   VERSION
cp-1       Ready,SchedulingDisabled   <none>   9m    v1.36.x
cp-2       Ready,SchedulingDisabled   <none>   8m    v1.36.x
cp-3       Ready,SchedulingDisabled   <none>   8m    v1.36.x
worker-1   Ready                      <none>   7m    v1.36.x
worker-2   Ready                      <none>   7m    v1.36.x
```

控制面显示 `SchedulingDisabled` 是 kubeasz 的默认行为：它给控制面打 `kubernetes.io/role=master` 并自动 cordon，避免业务 Pod 调度到控制面。`ROLES` 列显示 `<none>` 也正常，kubeasz 用的不是 `node-role.kubernetes.io/*` 标签。

```bash
kubectl get pod -A
```

预期：`cilium-*`、`coredns-*`、`metrics-server-*` 全部 Running。

```bash
kubectl get --raw='/readyz?verbose' | tail -3
```

预期最后一行是 `readyz check passed`。

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 增加工作节点 | 先 `ssh-copy-id`，再 `dk ezctl add-node k8s-01 192.168.2.23`（会自动写 `hosts` 并装好运行时、kubelet、CNI） |
| 一次加多台 | `dk ezctl add-nodes k8s-01 192.168.2.23 192.168.2.24` |
| 删除工作节点 | `dk ezctl del-node k8s-01 192.168.2.23` |
| 增加控制面 | `dk ezctl add-master k8s-01 192.168.2.14` |
| 升级集群 | 先更新 kubeasz 和二进制，再 `dk ezctl upgrade k8s-01` |
| 备份 etcd | `dk ezctl backup k8s-01` |
| 从备份恢复 | `dk ezctl restore k8s-01` |
| 销毁集群 | `dk ezctl destroy k8s-01`（会清空节点上的 Kubernetes 数据） |

新节点要先做免密、主机名和时间同步，并且是没装过 Kubernetes 的干净系统。升级和 kubeadm 一样，一次只跨一个小版本；升级前先做 [etcd 备份](/start/etcd-backup)，并确认节点上没有正在进行的发布。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `ezdown -D` 下载慢或超时 | 访问 GitHub 慢 | 配置代理后重试；海外环境可加 `-m standard` 换上游镜像源 |
| `Permission denied (publickey)` | 部署节点没有免密到目标节点 | 对每台节点重跑 `ssh-copy-id root@<ip>` |
| `01 prepare` 失败 | swap、时间同步或内核模块没就绪 | 看失败任务名，逐项修好后重跑 01 |
| 节点一直 `NotReady` | 06 network 没执行，或 CNI Pod 没 Running | `kubectl -n kube-system get pod` 看 cilium |
| `kubectl` 连不上 | 没执行 `source ~/.bashrc`，或 kubeconfig 没生成 | 重跑 `dk ezctl setup k8s-01 01` |
| 04 步报版本或镜像错误 | 手动改了 `K8S_VER` | 恢复 `ezctl new` 生成的值，重新下载对应版本 |

## 与 Kubespray 怎么选

- 国内网络、想要中文文档和离线包：**kubeasz**。
- 团队已经在用 Ansible、需要跟上 SIG 上游项目：**Kubespray**。
- 只是学习 Kubernetes 的安装过程：先 [kubeadm](/start/install/kubeadm)。

Kubespray 底层调用 kubeadm，kubeasz 是纯二进制安装；两者装出来的控制面组件和证书体系相同，学会一个，另一个主要是目录和命令的差异。

官方文档：https://github.com/easzlab/kubeasz

## 本文清单文件

以下文件位于仓库的 [`labs/install/kubeasz/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubeasz)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubeasz
```

::: details hosts

````ini [hosts]
# kubeasz inventory：3 控制面（etcd 同机）+ 2 工作节点
# 复制到 /etc/kubeasz/clusters/k8s-01/hosts 使用
[etcd]
192.168.2.11
192.168.2.12
192.168.2.13

[kube_master]
192.168.2.11 k8s_nodename='cp-1'
192.168.2.12 k8s_nodename='cp-2'
192.168.2.13 k8s_nodename='cp-3'

[kube_node]
192.168.2.21 k8s_nodename='worker-1'
192.168.2.22 k8s_nodename='worker-2'

[all:vars]
SECURE_PORT="6443"
CONTAINER_RUNTIME="containerd"
CLUSTER_NETWORK="cilium"
PROXY_MODE="ipvs"
SERVICE_CIDR="10.96.0.0/12"
CLUSTER_CIDR="10.244.0.0/16"
NODE_PORT_RANGE="30000-32767"
CLUSTER_DNS_DOMAIN="cluster.local"
ansible_python_interpreter=/usr/bin/python3
````

:::

::: details config-overrides.yml

````yaml [config-overrides.yml]
# 把这些字段合并进 /etc/kubeasz/clusters/k8s-01/config.yml
# K8S_VER 保留 ezctl new 生成的值，不要手改
CLUSTER_NAME: "k8s-01"

# API Server 证书要包含以后访问集群的地址：VIP、域名、第一个控制面
MASTER_CERT_HOSTS:
  - "192.168.2.100"   # 预留：以后用外部 LB 时使用
  - "k8s-api.home.arpa"
  - "192.168.2.11"

# 国内环境开启镜像加速
ENABLE_MIRROR_REGISTRY: true

# 与 Velero 默认的 kubelet 目录保持一致
KUBELET_ROOT_DIR: "/var/lib/kubelet"

# 默认安装 CoreDNS 和 metrics-server
dns_install: "yes"
metricsserver_install: "yes"
````

:::
