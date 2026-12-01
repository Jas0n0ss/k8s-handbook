---
level: "L2 · 核心"
difficulty: "基础"
duration: "45 分钟"
prereq: "集群部署、第一个应用"
---

# 架构与对象模型

> Kubernetes 不是「一堆 Docker 容器」，而是一台把期望状态不断收敛为现实状态的机器。理解这句话，后面所有对象、控制器和排错都会变得有迹可循。

## 你将学到

- 控制平面与工作节点各自负责什么，边界在哪里
- 一次 `kubectl apply` 从提交到 Pod 运行的完整路径
- 声明式 API、期望状态、协调循环（reconcile）的含义
- 一个 Kubernetes 对象的通用结构，以及 labels / annotations / ownerReferences 的区别
- 如何用 `kubectl explain` 和 API 发现命令自学任意资源

## 从「期望状态」开始

你写下的 YAML 不是「操作指令」，而是「期望状态」：

```yaml
spec:
  replicas: 3
```

这句话的含义不是「帮我启动 3 个容器」，而是「无论发生什么，请让这个 Deployment 始终有 3 个可用的 Pod」。某个 Pod 挂了，控制器会补一个；节点宕机了，调度器会在别的节点重建。这个「不断比较期望状态与实际状态，并采取行动」的过程，叫 **协调循环（reconciliation loop）**。

```mermaid
%% title: 控制循环：期望状态与实际状态
flowchart TB
  spec("期望状态<br/>spec"):::frontend --> cmp{{"控制器<br/>比较"}}:::security
  status[("实际状态<br/>status")]:::database --> cmp
  cmp -- 一致 --> noop("什么都不做"):::external
  cmp -- 不一致 --> act("采取行动<br/>创建 / 删除 / 更新"):::backend
  act -. 改变现实 .-> status
```

> 图：控制器是「水平触发」的：它不关心事件本身，只关心当前状态与期望状态的差异。

这也解释了一个常见疑问：为什么删除了一个 Pod，它又回来了？因为删除 Pod 只是改变了实际状态，而 Deployment 的期望状态仍然是 3 个副本。

## 控制平面

控制平面是集群的「大脑」，通常运行在 control-plane 节点上。

| 组件 | 职责 | 关键事实 |
| --- | --- | --- |
| kube-apiserver | 所有 API 请求的入口 | 唯一直接读写 etcd 的组件；无状态，可水平扩展 |
| etcd | 保存集群全部状态 | 强一致 KV；必须备份；磁盘延迟直接影响 API 性能 |
| kube-scheduler | 决定 Pod 跑在哪个节点 | 只负责「绑定」，不负责启动容器 |
| kube-controller-manager | 运行各类控制器 | Deployment、Node、Job、Endpoint 等控制循环 |
| cloud-controller-manager | 对接云厂商 | 负载均衡、节点生命周期、路由 |

```mermaid
%% title: 控制平面与节点的通信关系
flowchart TB
  u("kubectl / API 客户端"):::external
  subgraph cp["控制平面"]
    api("kube-apiserver"):::security
    etcd[("etcd")]:::database
    sch("kube-scheduler"):::backend
    cm("controller-manager"):::backend
  end
  subgraph nodes["工作节点"]
    k1("kubelet<br/>node-01"):::backend
    k2("kubelet<br/>node-02"):::backend
  end
  u -- REST --> api
  api <--> etcd
  sch -- watch / 绑定 Pod --> api
  cm -- watch / 更新 status --> api
  k1 -- watch / 上报状态 --> api
  k2 -- watch / 上报状态 --> api
```

> 图：所有组件都通过 API Server 通信，组件之间不直接对话。

### API Server 不只是「转发」

每个请求进入 API Server 后，大致经过：

1. **认证（Authentication）**：你是谁？客户端证书、Bearer Token、OIDC……
2. **授权（Authorization）**：你能做什么？RBAC、ABAC、Webhook。
3. **准入（Admission）**：请求是否合规？Mutating Webhook 先改，Validating Webhook 后校验。
4. **持久化**：写入 etcd，并通知 watch 的客户端。

这也是为什么很多「Pod 创建不出来」的问题，根因在准入控制器或配额，而不是镜像。

### etcd 的边界

- etcd 保存的是「集群状态」，不是容器日志或业务数据。
- 默认数据目录 `/var/lib/etcd`，生产环境应使用独立 SSD。
- etcd 挂掉时，已有 Pod 可能继续运行，但 API 不可用，控制器无法收敛。
- 备份 etcd 是集群灾备的底线，参见 [备份与恢复](../platform/backup)。

## 工作节点

| 组件 | 职责 | 关键事实 |
| --- | --- | --- |
| kubelet | 节点上的「代理人」 | watch 分配到本节点的 Pod，调用 CRI 启动容器 |
| 容器运行时 | 真正运行容器 | containerd / CRI-O，通过 CRI 接口对接 |
| kube-proxy | 实现 Service 转发 | iptables / IPVS 模式；Cilium 可替换它 |
| CNI 插件 | Pod 网络 | 分配 IP、配置路由、实现 NetworkPolicy |
| CSI 插件 | 存储挂载 | 把 PV 挂到 Pod 的 volumeMounts |

kubelet 不直接创建 Pod，它只是「让实际状态靠近 spec」：拉镜像、建沙箱、挂卷、启动容器、上报状态。容器运行时只认 CRI，不认 Kubernetes API。

## 一次 apply 的完整路径

```mermaid
%% title: 一次 kubectl apply 背后发生了什么
sequenceDiagram
  autonumber
  participant U as kubectl
  participant A as API Server
  participant E as etcd
  participant C as 控制器
  participant S as Scheduler
  participant K as kubelet
  U->>A: 提交 Deployment
  Note over A,E: 认证 → 授权 → 准入
  A->>E: 写入对象
  A-->>U: 201 Created
  C->>A: 创建 ReplicaSet / Pod
  S->>A: 为 Pod 绑定节点
  K->>A: 发现分到本节点的 Pod
  Note over S,K: 经 CRI 拉镜像、启动容器
  K-->>A: 更新 Pod status
```

> 图：一次部署的简化时序。真实链路还包括 CNI 分配 IP、CSI 挂载卷、探针上报等。

## 对象模型

### 通用结构

```yaml [object-anatomy.yaml]
apiVersion: apps/v1        # API 组 + 版本
kind: Deployment           # 资源类型
metadata:
  name: demoapp            # 命名空间内唯一
  namespace: demo          # 命名空间级资源才需要
  labels:                  # 用于选择、分组
    app: demoapp
  annotations:             # 用于附加信息，不参与选择
    owner: platform-team
spec:                      # 期望状态（你写）
  replicas: 2
  selector:
    matchLabels:
      app: demoapp
  template:
    metadata:
      labels:
        app: demoapp
    spec:
      containers:
        - name: app
          image: nginx:1.27
status:                    # 实际状态（控制器写）
  readyReplicas: 2
```

| 字段 | 谁写 | 用途 |
| --- | --- | --- |
| `apiVersion` / `kind` | 你 | 决定资源类型与版本 |
| `metadata.name` | 你 | 资源标识 |
| `metadata.labels` | 你 / 控制器 | 被 selector 选中，参与调度与策略 |
| `metadata.annotations` | 你 / 控制器 | 存放非标识性元数据，可被工具读取 |
| `metadata.ownerReferences` | 控制器 | 表达所有权，级联删除的依据 |
| `spec` | 你 | 期望状态 |
| `status` | 控制器 | 实际状态，只读 |

### 命名空间级 vs 集群级

```bash
# 查看资源是否属于命名空间
kubectl api-resources --namespaced=true | head
kubectl api-resources --namespaced=false | head
```

- 命名空间级：Pod、Deployment、Service、ConfigMap、PVC……
- 集群级：Node、Namespace、ClusterRole、StorageClass、CustomResourceDefinition……

命名空间不是「文件夹」，它影响：

- 名称作用域（同名资源可在不同 namespace 共存）
- RBAC 授权范围
- 资源配额与限制
- NetworkPolicy 的选择范围
- DNS 名称：`svc.namespace.svc.cluster.local`

### labels、annotations、ownerReferences

| 机制 | 是否参与选择 | 典型用途 |
| --- | --- | --- |
| labels | 是 | Service 选 Pod、Deployment 选 ReplicaSet、节点亲和 |
| annotations | 否 | Ingress 配置、证书签发、变更原因、监控抓取 |
| ownerReferences | 否 | 级联删除、控制器所有权 |

一个常见的排错场景：Service 的 `selector` 写错一个标签，Endpoints 就为空，访问直接失败。标签不是注释，它是「连接对象的线」。

## 声明式与命令式

| 方式 | 示例 | 适用 |
| --- | --- | --- |
| 命令式 | `kubectl run`、`kubectl create` | 临时调试、一次性操作 |
| 声明式 | `kubectl apply -f` | 可重复、可版本化、生产推荐 |

`apply` 会根据 `last-applied-configuration` 或服务端 `managedFields` 做三方合并。多人协作时，建议统一使用 Server-Side Apply：

```bash
kubectl apply --server-side -f demoapp.yaml
```

不要混用 `kubectl edit` 与 Git 中的 YAML，否则下一次 apply 可能覆盖手工修改，或者产生字段冲突。

## 实验：追踪一次对象创建

**目标**：提交一个 Deployment，沿着「kubectl → API Server → etcd → 控制器 → 调度器 → kubelet」的链路，亲眼看到每一环留下的证据。

**环境**：任意 1.28+ 集群；清单使用 [第一个应用](../start/first-app) 的 [`demoapp.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/start/first-app/demoapp.yaml)。

```bash
cd k8s-handbook/labs/start/first-app
```

```bash
kubectl create namespace demo
```

### 1. 看 kubectl 发出了哪些 HTTP 请求

```bash
kubectl apply -f demoapp.yaml -v=6 2>&1 | grep -E 'GET|POST|PATCH' | head -6
```

```text
I1201 10:00:00.100 round_trippers.go:560] GET https://k8s-api.home.arpa:6443/openapi/v3?timeout=32s 200 OK in 9 milliseconds
I1201 10:00:00.130 round_trippers.go:560] GET https://k8s-api.home.arpa:6443/apis/apps/v1/namespaces/demo/deployments/demoapp 404 Not Found in 3 milliseconds
I1201 10:00:00.140 round_trippers.go:560] POST https://k8s-api.home.arpa:6443/apis/apps/v1/namespaces/demo/deployments?fieldManager=kubectl-client-side-apply 201 Created in 12 milliseconds
I1201 10:00:00.150 round_trippers.go:560] GET https://k8s-api.home.arpa:6443/api/v1/namespaces/demo/services/demoapp 404 Not Found in 2 milliseconds
I1201 10:00:00.160 round_trippers.go:560] POST https://k8s-api.home.arpa:6443/api/v1/namespaces/demo/services?fieldManager=kubectl-client-side-apply 201 Created in 9 milliseconds
```

`apply` 先 `GET` 查对象是否存在：404 就 `POST` 创建，存在就 `PATCH` 更新。URL 本身就说明了 API 的组织方式：

| URL 片段 | 含义 |
| --- | --- |
| `/apis/apps/v1` | API 组 `apps`，版本 `v1`（Deployment 所在组） |
| `/api/v1` | 核心组（Pod、Service、ConfigMap 没有组名） |
| `/namespaces/demo/deployments/demoapp` | 命名空间 → 资源类型 → 对象名 |

再执行一次，观察变成了 `PATCH`：

```bash
kubectl apply -f demoapp.yaml -v=6 2>&1 | grep -E 'PATCH' | head -2
```

### 2. 直接调用 API，绕过 kubectl

kubectl 只是一个 HTTP 客户端。用 `kubectl proxy` 打开一个本地免认证代理，再用 curl 访问：

```bash
kubectl proxy --port=8001 &
```

```bash
curl -s http://127.0.0.1:8001/apis/apps/v1/namespaces/demo/deployments/demoapp | jq '{name: .metadata.name, replicas: .spec.replicas, ready: .status.readyReplicas, generation: .metadata.generation, observed: .status.observedGeneration}'
```

```json
{
  "name": "demoapp",
  "replicas": 2,
  "ready": 2,
  "generation": 1,
  "observed": 1
}
```

`generation` 是你提交的 spec 版本号，`observedGeneration` 是控制器已经处理到的版本号。两者相等，说明控制器已经「看到」了你的最新修改。

```bash
kill %1
```

### 3. 在 etcd 里找到这个对象

API Server 把对象存在 etcd 的 `/registry/<资源>/<命名空间>/<名字>` 下。在控制面节点上：

```bash
sudo crictl exec "$(sudo crictl ps --name etcd -q)" etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key get /registry/deployments/demo/demoapp --keys-only
```

```text
/registry/deployments/demo/demoapp
```

```bash
sudo crictl exec "$(sudo crictl ps --name etcd -q)" etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key get /registry/pods/demo --prefix --keys-only
```

```text
/registry/pods/demo/demoapp-6c9f7d8b5c-2xk9p
/registry/pods/demo/demoapp-6c9f7d8b5c-9m4qz
```

值是 protobuf 编码，不直接可读。**生产环境不要直接读写 etcd**，这里只为了确认「API 对象最终就是 etcd 里的一条 key」。

### 4. 跟着事件看控制器接力

```bash
kubectl get events -n demo --sort-by=.lastTimestamp -o custom-columns=TIME:.lastTimestamp,SOURCE:.source.component,OBJECT:.involvedObject.kind,REASON:.reason,MESSAGE:.message
```

```text
TIME                   SOURCE                    OBJECT       REASON              MESSAGE
2026-12-01T10:00:00Z   deployment-controller     Deployment   ScalingReplicaSet   Scaled up replica set demoapp-6c9f7d8b5c from 0 to 2
2026-12-01T10:00:00Z   replicaset-controller     ReplicaSet   SuccessfulCreate    Created pod: demoapp-6c9f7d8b5c-2xk9p
2026-12-01T10:00:00Z   replicaset-controller     ReplicaSet   SuccessfulCreate    Created pod: demoapp-6c9f7d8b5c-9m4qz
2026-12-01T10:00:00Z   default-scheduler         Pod          Scheduled           Successfully assigned demo/demoapp-6c9f7d8b5c-2xk9p to worker-1
2026-12-01T10:00:01Z   kubelet                   Pod          Pulled              Container image "ikubernetes/demoapp:v1.0" already present on machine
2026-12-01T10:00:01Z   kubelet                   Pod          Created             Created container: demoapp
2026-12-01T10:00:01Z   kubelet                   Pod          Started             Started container demoapp
```

按 `SOURCE` 列读，正好是一条接力链：Deployment 控制器创建 ReplicaSet → ReplicaSet 控制器创建 Pod → 调度器为 Pod 选节点 → 节点上的 kubelet 拉镜像、建容器、启动。**每个组件只做自己那一步，彼此之间只通过 API Server 上的对象通信。**

### 5. 查看所有权链

```bash
kubectl get pod -n demo -l app=demoapp -o jsonpath='{range .items[*]}{.metadata.name}{" -> "}{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}{"\n"}{end}'
```

```text
demoapp-6c9f7d8b5c-2xk9p -> ReplicaSet/demoapp-6c9f7d8b5c
demoapp-6c9f7d8b5c-9m4qz -> ReplicaSet/demoapp-6c9f7d8b5c
```

```bash
kubectl get rs -n demo -l app=demoapp -o jsonpath='{.items[0].metadata.ownerReferences[0].kind}/{.items[0].metadata.ownerReferences[0].name}'; echo
```

```text
Deployment/demoapp
```

`ownerReferences` 决定了垃圾回收：删除 Deployment 时，垃圾回收器沿着这条链删除 ReplicaSet 和 Pod。

### 6. 观察控制器自愈

一个终端持续观察：

```bash
kubectl get pods -n demo -l app=demoapp -w
```

另一个终端删除全部 Pod：

```bash
kubectl delete pod -n demo -l app=demoapp --wait=false
```

```text
NAME                       READY   STATUS        RESTARTS   AGE
demoapp-6c9f7d8b5c-2xk9p   1/1     Terminating   0          5m
demoapp-6c9f7d8b5c-9m4qz   1/1     Terminating   0          5m
demoapp-6c9f7d8b5c-h7w2x   0/1     Pending       0          0s
demoapp-6c9f7d8b5c-k8r4v   0/1     Pending       0          0s
demoapp-6c9f7d8b5c-h7w2x   0/1     ContainerCreating   0    0s
demoapp-6c9f7d8b5c-k8r4v   1/1     Running             0    4s
```

ReplicaSet 控制器发现「实际 0 个 < 期望 2 个」，立刻补建。删除 Pod 不会改变期望副本数，这就是声明式 API 与命令式脚本的本质区别。

### 7. 用 kubectl explain 查字段

```bash
kubectl api-resources --api-group=apps
```

```text
NAME                  SHORTNAMES   APIVERSION   NAMESPACED   KIND
controllerrevisions                apps/v1      true         ControllerRevision
daemonsets            ds           apps/v1      true         DaemonSet
deployments           deploy       apps/v1      true         Deployment
replicasets           rs           apps/v1      true         ReplicaSet
statefulsets          sts          apps/v1      true         StatefulSet
```

```bash
kubectl explain deployment.spec.strategy.rollingUpdate
```

```text
GROUP:      apps
KIND:       Deployment
VERSION:    v1

FIELD: rollingUpdate <RollingUpdateDeployment>

DESCRIPTION:
    Rolling update config params. Present only if DeploymentStrategyType =
    RollingUpdate.

FIELDS:
  maxSurge	<IntOrString>
  ...
  maxUnavailable	<IntOrString>
  ...
```

`kubectl explain` 给出的是**当前集群**的真实字段，比任何博客都准。

### 8. 清理

```bash
kubectl delete namespace demo
```

## 常见问题

| 现象 | 可能原因 | 排查入口 |
| --- | --- | --- |
| `apply` 报 `no matches for kind` | API 版本不存在 / CRD 未安装 | `kubectl api-resources`、`kubectl api-versions` |
| 对象创建成功但无 Pod | selector 不匹配 / 控制器未运行 | `describe deploy`、controller-manager 日志 |
| Pod 一直 Pending | 调度失败 / 资源不足 / 污点 | `describe pod` 的 Events |
| 删除对象后子对象残留 | ownerReferences 丢失 / finalizer 阻塞 | `kubectl get ... -o yaml` 查 owner 与 finalizers |
| `kubectl` 超时 | API Server / etcd 异常 | `kubectl get --raw /readyz?verbose` |
| 字段被「改回去」 | 多个控制器 / GitOps 同时写 | 查 `managedFields` 与 GitOps 状态 |

## 进阶挑战

1. 用 `kubectl get deploy demoapp -o yaml` 找到 `metadata.managedFields`，解释每个 manager 改了什么。
2. 创建一个 CRD，再用 `kubectl explain` 查看它的字段。
3. 给 Deployment 加一个不存在的 `serviceAccountName`，观察 Pod 创建在哪一步失败。
4. 用 `kubectl auth can-i` 验证当前用户对 `deployments` 的权限。
5. 画出你自己的集群架构图，标注每个组件的故障影响。

## 小结

- Kubernetes 的核心是「期望状态 + 控制器协调」，不是容器编排命令的集合。
- 所有组件通过 API Server 通信，etcd 是唯一的状态源。
- 对象由 `apiVersion / kind / metadata / spec / status` 构成，labels 负责选择，annotations 负责附加信息。
- 排错先问「期望状态是什么、实际状态是什么、哪个控制器没有收敛」。

## 延伸阅读

- [Kubernetes 组件](https://kubernetes.io/docs/concepts/overview/components/)
- [Kubernetes API 概念](https://kubernetes.io/docs/reference/using-api/)
- [控制器模式](https://kubernetes.io/docs/concepts/architecture/controller/)
- 下一章：[Pod 与容器](pod)
