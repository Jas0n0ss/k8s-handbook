# Cluster API：用 Kubernetes 管理 Kubernetes

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/cluster-api/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/cluster-api)，文末「本文清单文件」一节有完整内容。
:::

Cluster API（CAPI）把「集群」本身变成 Kubernetes 资源：在一个**管理集群**里写 `Cluster`、`KubeadmControlPlane`、`MachineDeployment` 等对象，控制器负责在云平台、虚拟化平台或裸金属上创建机器并组成**工作负载集群**。扩容就是改副本数，升级就是改版本号。

```mermaid
%% title: Cluster API：用一个管理集群创建多个集群
flowchart LR
  subgraph L_in["声明"]
    yaml("<b>Cluster YAML</b><br/>MachineDeployment"):::external
  end
  subgraph L_mgmt["管理集群"]
    capi("<b>CAPI 核心控制器</b>"):::backend
    kcp("<b>KubeadmControlPlane</b>"):::security
    infra("<b>Infrastructure<br/>Provider</b><br/>Docker /<br/>vSphere / AWS"):::cloud
  end
  subgraph L_out["工作负载集群"]
    wa("<b>集群 A</b>"):::frontend
    wb("<b>集群 B</b>"):::frontend
  end
  yaml -- "kubectl apply" --> capi
  capi --> kcp
  kcp --> infra
  infra -- "创建机器并引导" --> wa
  infra -- "创建机器并引导" --> wb
```

| 文件 | 说明 |
| --- | --- |
| `kind-capd.yaml` | 本地管理集群（kind），挂载 Docker socket |

```mermaid
%% title: Cluster API 本地实验流程
flowchart LR
  subgraph L_mgmt["管理集群"]
    kind("<b>kind 建管理集群</b><br/>capi-mgmt"):::external
    init("<b>clusterctl<br/>init</b><br/>docker provider"):::security
    gen("<b>generate<br/>cluster</b><br/>capi-demo.yaml"):::backend
    apply("<b>kubectl apply</b><br/>创建机器"):::messagebus
  end
  subgraph L_work["工作负载集群"]
    kc("<b>取 kubeconfig</b><br/>+ Cilium"):::cloud
    ver("<b>验收</b><br/>clusterctl<br/>describe"):::frontend
  end
  kind --> init
  init --> gen
  gen --> apply
  apply --> kc
  kc --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 控制机 | 能运行 Docker；kind、kubectl、clusterctl 已安装 |
| 资源 | 管理集群 + 工作负载集群都是容器，至少留 4C/8G |
| 镜像 | 本地或镜像仓库里有对应版本的 `kindest/node` 镜像 |
| 版本 | `clusterctl` 与 provider 版本匹配；工作负载集群按 Kubernetes v1.37.0 演示（需要 `kindest/node:v1.37.0` 镜像） |

## 本地实验：Docker provider（CAPD）

CAPD 用 Docker 容器模拟机器，只用于学习和测试。

### 1. 创建管理集群

```bash
brew install kind clusterctl
```

```bash
kind create cluster --config kind-capd.yaml
```

预期输出最后一行是 `Set kubectl context to "kind-capi-mgmt"`。

### 2. 安装 Docker provider

```bash
export CLUSTER_TOPOLOGY=true
```

```bash
clusterctl init --infrastructure docker
```

这一步会安装 CAPI 核心控制器、kubeadm bootstrap/control-plane provider 和 Docker infrastructure provider。等所有 Pod 就绪：

```bash
kubectl get pod -A | grep -E 'capi|capd'
```

预期 `capi-controller-manager`、`capi-kubeadm-*`、`capd-controller-manager` 全部 Running（它们分布在不同命名空间）。

### 3. 生成并创建工作负载集群

```bash
clusterctl generate cluster capi-demo --flavor development --kubernetes-version v1.37.0 --control-plane-machine-count=1 --worker-machine-count=1 > capi-demo.yaml
```

```bash
kubectl apply -f capi-demo.yaml
```

预期创建出 `Cluster`、`KubeadmControlPlane`、`MachineDeployment`、`DockerMachineTemplate` 等对象。

### 4. 取 kubeconfig 并装 CNI

```bash
clusterctl get kubeconfig capi-demo > capi-demo.kubeconfig
```

```bash
helm repo add cilium https://helm.cilium.io/ && helm repo update
```

```bash
helm --kubeconfig capi-demo.kubeconfig install cilium cilium/cilium -n kube-system
```

工作负载集群没有 CNI 时节点会一直 `NotReady`，这是正常现象，装完 CNI 就好。

### 5. 验收

```bash
clusterctl describe cluster capi-demo
```

预期所有 `Machine` 的 `Ready` 为 `True`，`Cluster` 状态为 `Provisioned`。

```bash
kubectl --kubeconfig capi-demo.kubeconfig get nodes
```

预期 1 个控制面 + 1 个工作节点，全部 `Ready`。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `kind create cluster` 报 Docker 连接失败 | Docker 没启动，或 socket 没挂载 | 确认 Docker Desktop/daemon 运行，`kind-capd.yaml` 已挂载 `/var/run/docker.sock` |
| 机器一直 `Provisioning` | 拉不到 `kindest/node` 镜像 | 预拉对应版本镜像，或换成本地已有版本 |
| 工作负载集群节点 `NotReady` | 没装 CNI | 用 `capi-demo.kubeconfig` 安装 Cilium |
| `clusterctl describe` 报权限错误 | kubeconfig 指错集群 | `kubectl config current-context` 确认是 `kind-capi-mgmt` |
| 删除后资源残留 | 只删了工作负载集群 | 按顺序删 `Cluster`，再 `kind delete cluster --name capi-mgmt` |

## 体验声明式运维

扩容工作节点（`CLUSTER_TOPOLOGY=true` 生成的是基于 ClusterClass 的集群，副本数在 `Cluster` 对象里改，MachineDeployment 名字带随机后缀）：

```bash
kubectl patch cluster capi-demo --type json -p '[{"op":"replace","path":"/spec/topology/workers/machineDeployments/0/replicas","value":3}]'
```

```bash
kubectl get machines -w
```

升级：修改 `Cluster` 对象 `spec.topology.version`，控制器会逐台创建新版本机器并替换旧机器。

清理：

```bash
kubectl delete cluster capi-demo
```

```bash
kind delete cluster --name capi-mgmt
```

## 生产 provider

| 环境 | Provider |
| --- | --- |
| VMware vSphere | CAPV |
| Proxmox | CAPMOX（社区） |
| 裸金属 | Metal3、Tinkerbell |
| AWS / Azure / GCP | CAPA / CAPZ / CAPG |
| OpenStack | CAPO |

不同 provider 的机器模板和镜像准备差别较大，按各自文档进行。Talos 也提供 CAPI 的 bootstrap 和 control plane provider。

官方文档：https://cluster-api.sigs.k8s.io

## 本文清单文件

以下文件位于仓库的 [`labs/install/cluster-api/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/cluster-api)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/cluster-api
```

::: details kind-capd.yaml

````yaml [kind-capd.yaml]
# 管理集群：kind + 挂载 Docker socket，让 Cluster API 的 Docker provider（CAPD）能创建容器作为节点
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: capi-mgmt
networking:
  ipFamily: ipv4
nodes:
  - role: control-plane
    extraMounts:
      - hostPath: /var/run/docker.sock
        containerPath: /var/run/docker.sock
````

:::
