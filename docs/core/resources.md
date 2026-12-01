---
level: "L2 · 核心"
difficulty: "基础"
duration: "55 分钟"
prereq: "架构与对象模型、kubectl 基本操作"
---

# 资源管理与 API 群组

> 在 Kubernetes 里，「资源」不是抽象名词：每一个对象都对应一个带版本号的 HTTP 路径，每一类资源都属于某个 API 群组。理解这层映射，你看 YAML 的方式会从「背字段」变成「查接口」。

## 你将学到

- API 群组、版本与资源发现命令
- 对象类资源的通用格式与身份字段
- 命名空间的作用边界
- Node 对象的 `capacity` / `allocatable` / Conditions
- 标签选择器语法、`kubectl` 的两种管理方式与配额基础

## API 群组与版本

Kubernetes 的 API 是一棵可发现的树：核心组在 `/api/v1`，其他组在 `/apis/<group>/<version>`。

| 路径 | 典型资源 |
| --- | --- |
| `/api/v1` | Pod、Service、Namespace、Node |
| `/apis/apps/v1` | Deployment、StatefulSet、DaemonSet |
| `/apis/batch/v1` | Job、CronJob |
| `/apis/networking.k8s.io/v1` | Ingress、NetworkPolicy |

```mermaid
%% title: API 分组与资源
flowchart LR
  subgraph L_entry["入口"]
    k("<b>kubectl</b>"):::external
    api("<b>kube-apiserver</b>"):::security
  end
  subgraph L_group["API 组"]
    core("<b>/api/v1</b><br/>核心组"):::backend
    apps("<b>/apis/apps/v1</b>"):::backend
    batch("<b>/apis/batch/v1</b>"):::backend
    net("<b>networking.k8s.io/v1</b>"):::backend
    crd("<b>shop.example.com/v1</b><br/>CRD"):::messagebus
  end
  subgraph L_res["资源"]
    p[("<b>pods services</b><br/>namespaces nodes")]:::database
    w[("<b>deployments</b><br/>statefulsets<br/>daemonsets")]:::database
    j[("<b>jobs</b><br/>cronjobs")]:::database
    i[("<b>ingresses</b><br/>networkpolicies")]:::database
    x[("<b>自定义对象</b>")]:::database
  end
  k --> api
  api --> core
  api --> apps
  api --> batch
  api --> net
  api --> crd
  core --> p
  apps --> w
  batch --> j
  net --> i
  crd --> x
```

版本号代表稳定性：`v1alpha1` 默认关闭、随时可能删除；`v1beta1` 默认开启但字段可能变化；`v1` 向后兼容。升级集群前先查废弃清单——`extensions/v1beta1` Ingress 在 1.22 移除，`batch/v1beta1` CronJob 与 `policy/v1beta1` PDB 在 1.25 移除。

```bash
kubectl api-versions
kubectl api-resources --api-group=apps -o wide
kubectl get --raw /apis/apps/v1 | jq -r '.resources[].name'
kubectl explain deployment.spec.strategy --api-version=apps/v1
```

## 对象的通用格式

所有对象类资源都遵循同一骨架：`apiVersion + kind` 决定类型与版本，`metadata` 描述身份，`spec` 是你写的期望状态，`status` 是控制器写的实际状态。

| 字段 | 谁写 | 说明 |
| --- | --- | --- |
| `apiVersion` / `kind` | 你 | 决定资源类型与版本，创建后不可修改 |
| `metadata.name` | 你 | 同命名空间内唯一；多数资源支持 `generateName` |
| `metadata.uid` | API Server | 对象全生命周期唯一，删除重建会变 |
| `metadata.resourceVersion` | API Server | 乐观锁版本号，`replace` 冲突时用它排查 |
| `metadata.generation` | API Server | `spec` 每变更一次加一，判断控制器是否已处理 |

## 命名空间

命名空间是「名称作用域 + 授权边界 + 配额边界」的三合一，不是目录。集群自带 `default`、`kube-system`、`kube-public`、`kube-node-lease` 四个，最后一个是节点心跳租约，用来减少 Node 状态写入压力。它影响同名资源能否共存、RBAC 授权范围、ResourceQuota 作用域与 DNS 名称 `svc.namespace.svc.cluster.local`；跨命名空间引用对象必须写全名，NetworkPolicy 默认也只在本命名空间生效。

::: warning 删除命名空间是异步的

要等其中所有资源（包括 CRD 实例、聚合 API 资源）清理完。卡在 `Terminating` 时先用 `kubectl api-resources --verbs=list --namespaced -o name` 逐个确认残留对象，再查 finalizer；直接清空 `spec.finalizers` 会让残留资源变成孤儿。
:::

## 节点资源与 Node 对象

Node 是集群级资源，通常由 kubelet 通过 `--register-node` 自动注册，node controller 维护状态。`spec` 里有 `podCIDR`、`taints`、`unschedulable`（对应 `kubectl cordon`）；`status` 里有 `capacity`、`allocatable`、`conditions`、`addresses`。`capacity` 是节点总资源，`allocatable` 是扣掉 `kube-reserved`、`system-reserved`、`eviction-hard` 后能分给 Pod 的量；调度器只看 `allocatable`，所以「节点还有内存但 Pod Pending」通常是预留导致的。

| Condition | 含义 | 典型影响 |
| --- | --- | --- |
| `Ready` | kubelet 正常且能上报 | `False` 时节点不接收新 Pod |
| `MemoryPressure` | 内存不足 | kubelet 驱逐 BestEffort Pod |
| `DiskPressure` | 磁盘或 inode 不足 | 镜像回收、Pod 被驱逐 |
| `NetworkUnavailable` | CNI 未就绪 | Pod 网络不通 |

```bash
kubectl describe node k8s-node01
kubectl label node k8s-node01 disktype=ssd
```

节点标签是调度与拓扑的基础：`kubernetes.io/hostname`、`kubernetes.io/os`、`kubernetes.io/arch`、`topology.kubernetes.io/zone` 由系统维护，自定义标签配合 `nodeSelector` 与节点亲和使用。

## 标签、选择器与注解

标签是「连接对象的线」，选择器是「读这根线的方式」：

```bash
kubectl get pods -l app=web,tier=frontend     # 等值，多个条件是 AND
kubectl get pods -l 'env!=dev'                # 没有该标签的对象也会命中
kubectl get pods -l 'env in (dev,staging)'    # 集合
```

标签参与选择，注解不参与。注解会被工具读取，例如 Ingress 参数、证书签发、变更说明，总量受 256 KiB 限制。生产环境建议统一使用 `app.kubernetes.io/name`、`instance`、`version`、`managed-by` 这套标准标签，便于 Helm、监控与成本分摊识别。

## 用 kubectl 管理资源

- 声明式：`apply` / `diff` / `delete -f`，可版本化、可重复，生产推荐；
- 命令式：`create` / `run` / `expose`，适合临时验证与生成 YAML 草稿；
- 局部修改：`label` / `annotate` / `patch` / `scale` / `set image`，精确变更单个字段；
- 交互修改：`edit`，调试可以，但容易与 Git 中的 YAML 冲突。

```bash
kubectl create ns demo --dry-run=client -o yaml
kubectl apply --server-side --field-manager=handbook -f ns-with-labels.yaml
kubectl get pods -A --field-selector status.phase=Running -o name
```

## 资源配额与限制范围

ResourceQuota 限制「命名空间总量」，LimitRange 限制「单个对象的默认值与上下限」：

```yaml [quota-and-limits.yaml]
apiVersion: v1
kind: ResourceQuota
metadata:
  name: eshop-quota
  namespace: eshop
spec:
  hard:
    requests.cpu: "2"
    requests.memory: 2Gi
    limits.memory: 4Gi
    pods: "10"
---
apiVersion: v1
kind: LimitRange
metadata:
  name: eshop-limits
  namespace: eshop
spec:
  limits:
    - type: Container
      default: {cpu: 200m, memory: 256Mi}
      defaultRequest: {cpu: 100m, memory: 128Mi}
      max: {cpu: "1", memory: 1Gi}
```

- 配额里一旦出现 `requests.cpu` 或 `limits.memory`，该命名空间内**所有** Pod 都必须设置对应字段，否则创建被拒；
- LimitRange 的 `default` / `defaultRequest` 在准入阶段先补齐，再接受配额检查，所以两者通常一起用；配额按命名空间独立计算，不感知节点容量。

## 动手实验

**环境**：任意 1.28+ 集群；清单位于 [`labs/core/resources/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/resources)。

```bash
cd k8s-handbook/labs/core/resources
```

### 实验一：命名空间、标签、LimitRange 与配额

**目标**：亲眼看到 LimitRange 给没写 `resources` 的容器补默认值、拒绝超出上限的 Pod，以及 ResourceQuota 卡住超额的副本。

**步骤 1 · 创建带标签的命名空间**

```yaml [ns-with-labels.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: eshop
  labels:
    app: eshop
    env: dev
```

```bash
kubectl apply -f ns-with-labels.yaml
```

```bash
kubectl get ns eshop --show-labels
```

```text
NAME    STATUS   AGE   LABELS
eshop   Active   5s    app=eshop,env=dev,kubernetes.io/metadata.name=eshop
```

`kubernetes.io/metadata.name` 是 API Server 自动加的标签，NetworkPolicy 用它按名字选择命名空间。修改标签并按标签筛选：

```bash
kubectl label ns eshop env=staging --overwrite
```

```bash
kubectl get ns -l env=staging
```

```text
NAME    STATUS   AGE
eshop   Active   30s
```

**步骤 2 · 设置配额与默认值**

```yaml [quota-and-limits.yaml]
apiVersion: v1
kind: ResourceQuota
metadata:
  name: eshop-quota
  namespace: eshop
spec:
  hard:
    requests.cpu: "2"
    requests.memory: 2Gi
    limits.memory: 4Gi
    pods: "10"
---
apiVersion: v1
kind: LimitRange
metadata:
  name: eshop-limits
  namespace: eshop
spec:
  limits:
    - type: Container
      default: {cpu: 200m, memory: 256Mi}
      defaultRequest: {cpu: 100m, memory: 128Mi}
      max: {cpu: "1", memory: 1Gi}
```

```bash
kubectl apply -f quota-and-limits.yaml
```

```bash
kubectl describe quota eshop-quota -n eshop
```

```text
Name:            eshop-quota
Namespace:       eshop
Resource         Used  Hard
--------         ----  ----
limits.memory    0     4Gi
pods             0     10
requests.cpu     0     2
requests.memory  0     2Gi
```

**步骤 3 · 不写 resources 的 Pod 被补上默认值**

```bash
kubectl run web -n eshop --image=nginx:1.27 --labels='app=web,tier=frontend'
```

```bash
kubectl get pod web -n eshop -o jsonpath='{.spec.containers[0].resources}' | jq
```

```json
{
  "limits": { "cpu": "200m", "memory": "256Mi" },
  "requests": { "cpu": "100m", "memory": "128Mi" }
}
```

命令里没有写任何资源，这些值是 LimitRange 准入插件在 Pod 写入 etcd 之前注入的。配额同步开始计数：

```bash
kubectl get quota eshop-quota -n eshop -o jsonpath='{.status.used}' | jq
```

```json
{ "limits.memory": "256Mi", "pods": "1", "requests.cpu": "100m", "requests.memory": "128Mi" }
```

::: tip 为什么需要 LimitRange
命名空间一旦设置了 `requests.cpu` 等配额，所有新 Pod 都**必须**声明对应的资源，否则直接被拒绝。LimitRange 的默认值让没写 `resources` 的 Pod 也能通过。
:::

**步骤 4 · 超过 LimitRange 上限的 Pod 被拒绝**

```yaml [big-pod.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: big
  namespace: eshop
spec:
  containers:
    - name: app
      image: nginx:1.27
      resources:
        requests: {cpu: "1", memory: 256Mi}
        limits: {cpu: "2", memory: 512Mi}
```

```bash
kubectl apply -f big-pod.yaml
```

```text
Error from server (Forbidden): error when creating "big-pod.yaml": pods "big" is forbidden: maximum cpu usage per Container is 1, but limit is 2
```

请求在准入阶段被拒绝，对象根本没有写入 etcd。

**步骤 5 · 配额卡住超额副本**

```yaml [quota-burst.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: burst
  namespace: eshop
spec:
  replicas: 12
  selector:
    matchLabels: {app: burst}
  template:
    metadata:
      labels: {app: burst}
    spec:
      containers:
        - name: app
          image: nginx:1.27
```

```bash
kubectl apply -f quota-burst.yaml
```

```bash
kubectl get deploy burst -n eshop
```

```text
NAME    READY   UP-TO-DATE   AVAILABLE   AGE
burst   9/12    9            9           30s
```

配额 `pods: 10`，已有 `web` 占 1 个，所以只创建出 9 个。Deployment 对象本身创建成功了，失败发生在 ReplicaSet 创建 Pod 时，所以要去 ReplicaSet 的事件里找原因：

```bash
kubectl describe rs -n eshop -l app=burst | grep -m1 FailedCreate
```

```text
  Warning  FailedCreate  10s (x6 over 30s)  replicaset-controller  Error creating: pods "burst-7f8d9c6b5-xxxxx" is forbidden: exceeded quota: eshop-quota, requested: pods=1, used: pods=10, limited: pods=10
```

```bash
kubectl describe quota eshop-quota -n eshop | grep -E 'pods|requests.cpu'
```

```text
pods             10    10
requests.cpu     1     2
```

这是生产中很常见的现象：`kubectl apply` 成功，但副本数一直不够。排查时要沿着 Deployment → ReplicaSet → 事件查下去。

**步骤 6 · 清理**

```bash
kubectl delete namespace eshop
```

### 实验二：读懂 Node 对象

**目标**：理解 `capacity` 与 `allocatable` 的差额、Conditions 的含义，以及「Node 对象」和「真实节点」的区别。

**步骤 1 · 查看真实节点的容量与可分配资源**

```bash
kubectl get node worker-1 -o jsonpath='{"capacity:    "}{.status.capacity}{"\n"}{"allocatable: "}{.status.allocatable}{"\n"}'
```

```text
capacity:    {"cpu":"4","ephemeral-storage":"81106868Ki","memory":"8128112Ki","pods":"110"}
allocatable: {"cpu":"4","ephemeral-storage":"74747931528","memory":"8025712Ki","pods":"110"}
```

`allocatable = capacity - 系统预留 - kubelet 预留 - 驱逐阈值`。调度器只看 `allocatable`。如果 kubelet 配置了 `systemReserved`、`kubeReserved`（见 [kubeadm 高可用](../start/install/kubeadm) 中的配置），差额会更明显。

**步骤 2 · 看节点上已分配了多少**

```bash
kubectl describe node worker-1 | sed -n '/Allocated resources/,/Events/p'
```

```text
Allocated resources:
  (Total limits may be over 100 percent, i.e., overcommitted.)
  Resource           Requests     Limits
  --------           --------     ------
  cpu                350m (8%)    200m (5%)
  memory             198Mi (2%)   426Mi (5%)
```

`Requests` 总和决定还能不能调度新 Pod；`Limits` 总和可以超过 100%（超卖）。

**步骤 3 · 手工创建一个 Node 对象**

```yaml [node-demo.yaml]
apiVersion: v1
kind: Node
metadata:
  name: temp-node.home.arpa
  labels:
    kubernetes.io/hostname: temp-node.home.arpa
spec:
  podCIDR: 10.244.6.0/24
```

```bash
kubectl apply -f node-demo.yaml
```

```bash
kubectl get node temp-node.home.arpa
```

```text
NAME                  STATUS     ROLES    AGE   VERSION
temp-node.home.arpa   NotReady   <none>   10s
```

```bash
kubectl get node temp-node.home.arpa -o jsonpath='{.spec.taints}' | jq
```

```json
[
  { "effect": "NoSchedule", "key": "node.kubernetes.io/not-ready" },
  { "effect": "NoExecute", "key": "node.kubernetes.io/unreachable" }
]
```

没有 kubelet 来汇报心跳，节点控制器把它标记为 `NotReady` 并加上污点，所以不会有 Pod 调度过去。这说明：**Node 只是 API 里的一个对象，真正的节点是 kubelet 注册并持续汇报出来的。**

::: warning 实验后立即删除
手工创建的 Node 只用于理解结构，不要在生产集群模仿。
:::

```bash
kubectl delete node temp-node.home.arpa
```

## 验证清单

- [ ] 能说出 `apps/v1` 对应的完整请求路径
- [ ] `kubectl explain deploy --api-version=apps/v1` 能查到字段
- [ ] 命名空间标签变更后，`-l env=staging` 能筛选到它
- [ ] Node 的 `allocatable` 小于 `capacity`，能解释差额来源
- [ ] 未写 `resources` 的 Pod 被 LimitRange 补上默认值，超额创建被配额拒绝

## 常见问题与排错

| 现象 | 可能原因 | 排查入口 |
| --- | --- | --- |
| `no matches for kind` | `apiVersion` 写错或 CRD 未安装 | `kubectl api-resources`、`api-versions` |
| `namespaces "demo" is forbidden` | RBAC 未授权该命名空间 | `kubectl auth can-i --list -n demo` |
| 命名空间一直 `Terminating` | finalizer 或残留资源 | `kubectl get ns demo -o yaml` |
| `exceeded quota` | 配额已满或字段缺失 | `kubectl describe quota -n eshop` |

## 进阶挑战

1. 用 `kubectl get --raw /openapi/v3` 找出 `apps/v1` 的 schema 路径，再用 `jq` 提取 Deployment 的必填字段。
2. 用 `kubectl auth can-i --list -n eshop` 解释当前用户在该命名空间能做什么、不能做什么。
3. 给命名空间加一个 `scopes: BestEffort` 的配额，观察普通 Pod 与 BestEffort Pod 的不同结果。
4. 用 `--field-selector` 找出所有 `spec.nodeName` 为某节点的 Pod，并解释为什么字段选择器只支持有限字段。

## 小结

- 每个对象都是某个 API 群组、某个版本下的 HTTP 资源，`apiVersion` 决定路径。
- 对象通用结构是 `apiVersion / kind / metadata / spec / status`，`uid`、`resourceVersion`、`generation` 各有用途；命名空间是名称、授权、配额的三重边界。
- Node 是集群级资源，调度只看 `allocatable`；标签负责选择，注解负责携带信息。

## 延伸阅读

- [Kubernetes API 概念](https://kubernetes.io/docs/reference/using-api/)
- [命名空间](https://kubernetes.io/docs/concepts/overview/working-with-objects/namespaces/)
- 原书示例：[chapter3](https://github.com/iKubernetes/Kubernetes_Advanced_Practical_2rd/tree/main/chapter3)
- 下一章：[Pod 与容器](pod)
