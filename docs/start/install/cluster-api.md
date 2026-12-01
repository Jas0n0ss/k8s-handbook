# Cluster API：用 Kubernetes 管理 Kubernetes

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/cluster-api/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/cluster-api)，文末「本文清单文件」一节有完整内容。
:::

Cluster API（CAPI）把「集群」本身变成 Kubernetes 资源：在一个**管理集群**里写 `Cluster`、`KubeadmControlPlane`、`MachineDeployment` 等对象，控制器负责在云平台、虚拟化平台或裸金属上创建机器并组成**工作负载集群**。扩容就是改副本数，升级就是改版本号。

```mermaid
flowchart LR
    subgraph MGMT[管理集群]
        CAPI[CAPI 核心控制器]
        CP[KubeadmControlPlane 控制器]
        INFRA[Infrastructure Provider<br/>Docker / vSphere / AWS / Proxmox ...]
    end
    YAML[Cluster / MachineDeployment YAML] --> MGMT
    MGMT -->|创建机器并引导| W1[工作负载集群 A]
    MGMT -->|创建机器并引导| W2[工作负载集群 B]
```

| 文件 | 说明 |
| --- | --- |
| `kind-capd.yaml` | 本地管理集群（kind），挂载 Docker socket |

## 本地实验：Docker provider（CAPD）

CAPD 用 Docker 容器模拟机器，只用于学习和测试。需要 Docker、kind、kubectl、clusterctl。

```bash
brew install kind clusterctl
```

```bash
kind create cluster --config kind-capd.yaml
```

```bash
export CLUSTER_TOPOLOGY=true
```

```bash
clusterctl init --infrastructure docker
```

生成并创建一个 1 控制面 + 1 工作节点的集群（版本需要有对应的 `kindest/node` 镜像）：

```bash
clusterctl generate cluster capi-demo --flavor development --kubernetes-version v1.37.0 --control-plane-machine-count=1 --worker-machine-count=1 > capi-demo.yaml
```

```bash
kubectl apply -f capi-demo.yaml
```

```bash
clusterctl describe cluster capi-demo
```

```bash
clusterctl get kubeconfig capi-demo > capi-demo.kubeconfig
```

工作负载集群没有 CNI 时节点为 `NotReady`，安装一个即可：

```bash
helm --kubeconfig capi-demo.kubeconfig install cilium cilium/cilium -n kube-system
```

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
