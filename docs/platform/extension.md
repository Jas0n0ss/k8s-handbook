---
level: "L3 · 平台"
difficulty: "进阶"
duration: "90 分钟"
prereq: "核心对象、RBAC、集群部署"
---

# Kubernetes 系统扩展：CRD、聚合 API 与 Operator

> Kubernetes 的内置资源覆盖不了所有领域。CRD 让你声明新的资源类型，聚合 API 让独立的 API Server 接入同一套发现与鉴权，Operator 则把运维知识写成控制器。本章沿着这三条路径扩展控制平面，并补上多 control-plane 的高可用基础。

## 你将学到

- CRD 的 v1 结构、版本字段、structural schema、printer columns 与 status 子资源。
- 控制器/Operator 的 reconcile 循环，finalizer、ownerReference 与 leader election 的作用。
- 用 APIService 把外部 API Server 接入 kube-apiserver，以及它需要的 TLS 与 RBAC 委托。
- RBAC 聚合规则，以及多 control-plane + etcd 的高可用要点。

## 扩展控制平面的三条路径

CRD 是最轻的扩展：向 kube-apiserver 注册新的 group/version/kind，对象存进 etcd，读写、watch、RBAC、发现都由 kube-apiserver 直接处理，不需要额外进程。代价是只能使用通用 API 语义，无法自定义存储或特殊子资源行为。

聚合 API 把请求代理给一个独立运行的 API Server。这个 server 自己实现 REST 语义、存储和业务逻辑，但通过 `APIService` 注册到主 apiserver，客户端仍然只面对一个 API 端点。它适合需要 protobuf、特殊存储或复杂生命周期的场景，代价是要自己处理 TLS、鉴权委托和高可用。

```mermaid
%% title: 扩展 Kubernetes API 的三种方式
flowchart LR
  subgraph L_client["客户端"]
    u("<b>kubectl /<br/>client-go</b>"):::external
    c("<b>Controller /<br/>Operator</b><br/>watch +<br/>reconcile"):::backend
  end
  subgraph L_api["API Server"]
    a("<b>kube-apiserver</b>"):::security
    x("<b>extension<br/>apiserver</b><br/>APIService 代理"):::backend
  end
  subgraph L_store["存储"]
    e[("<b>etcd</b><br/>内置资源 + CRD")]:::database
    d[("<b>自有存储</b>")]:::database
  end
  u --> a
  a -- "内置 / CRD" --> e
  a -- "聚合层代理" --> x
  x --> d
  c -- "watch" --> a
```

| 方式 | 新增资源类型 | 数据存储 | 适用场景 |
| --- | --- | --- | --- |
| CRD | 是，声明式 | etcd | 绝大多数领域资源 |
| 聚合 API | 是，独立 server | 自定义 | 特殊语义、性能或协议需求 |
| Operator | 否，组合 CRD 与控制器 | 通过 CRD 存 etcd | 有状态应用的运维自动化 |

## CRD：把自定义资源变成一等公民

`apiextensions.k8s.io/v1` 要求每个版本提供 structural schema：必须有 `type: object`，未知字段默认被裁剪，`x-kubernetes-preserve-unknown-fields` 只应在必要时使用。`v1beta1` 在 v1.22 已移除，旧清单必须迁移；`versions` 列表中只能有一个 `storage: true`，其余版本靠 conversion webhook 转换。

`additionalPrinterColumns` 决定 `kubectl get` 的列，`subresources.status` 把 spec 与 status 分开：普通更新写 spec，控制器通过 `/status` 子资源写状态，两者不会互相覆盖。`subresources.scale` 还能让 HPA 和 `kubectl scale` 识别自定义资源；v1.31 支持用 CEL 的 `x-kubernetes-validations` 写跨字段校验。

## 控制器与 Operator

控制器从 informer 缓存里读对象，把 key 放进 workqueue，然后执行 reconcile：读取实际状态，计算与期望状态的差异，发起变更，再返回。这个过程是 level-triggered 而不是 edge-triggered，所以重复执行必须幂等；失败就重新入队，直到成功或达到重试上限。

Operator 是“CRD + 控制器 + RBAC + 部署清单”的打包，核心是把领域知识编码进 reconcile。删除外部资源前要先清理，靠的是 finalizer：控制器给对象加上 finalizer，删除时先做清理，完成后移除 finalizer，对象才真正消失。`ownerReferences` 让垃圾回收器在父对象删除时级联清理子对象；多个副本运行时必须开启 leader election，否则会重复执行同一动作。

## 聚合 API Server

聚合 API 的关键是 `APIService`：它声明 group、version 和一个 Service，kube-apiserver 收到该组请求后先完成认证，再把请求代理给这个 Service。扩展 apiserver 必须能验证用户身份，因此需要 `system:auth-delegator` 权限去调用 TokenReview 和 SubjectAccessReview；还需要读取 `kube-system/extension-apiserver-authentication` ConfigMap，拿到客户端 CA 配置。

TLS 是第二个硬要求。生产环境在 `APIService` 里写 `caBundle`，让 kube-apiserver 校验扩展 server 的证书；`insecureSkipTLSVerify: true` 只适合实验。`Available` condition 为 False 时，对应组的资源会从 `kubectl api-resources` 消失，请求返回 503。

## RBAC 聚合

聚合 ClusterRole 不直接写 rules，而是用 `aggregationRule` 选择一组带标签的 ClusterRole，控制器把它们的 rules 合并进来。内置的 `admin`、`edit`、`view` 就是这样实现的：给自定义角色打上 `rbac.authorization.k8s.io/aggregate-to-edit: "true"`，它的权限就会自动进入 `edit`。聚合角色不能手工改 rules，下一次同步会覆盖；要调整权限，只能改被选中的角色或标签。

## 控制平面高可用

多 control-plane 的前提是一个稳定接入地址：`kubeadm init --control-plane-endpoint` 指向 VIP 或负载均衡器，后续 `kubeadm join --control-plane` 都连这个地址。apiserver 无状态，controller-manager 与 scheduler 通过 leader election 保证同一时刻只有一个实例工作。

stacked etcd 与 control-plane 同机部署，3 个节点容忍 1 个故障，5 个容忍 2 个；2 个节点没有意义，因为 quorum 需要多数派。规模较大时改用 external etcd，把 etcd 独立到低延迟磁盘上。etcd 要定期做 snapshot 并实际演练恢复；只有备份文件、没有恢复流程，等于没有备份。

## 动手实验

**环境**：任意 1.30+ 集群；清单位于 [`labs/platform/extension/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/extension)。

```bash
cd k8s-handbook/labs/platform/extension
```

### 实验一：定义 User CRD、状态子资源与打印列

**目标**：注册 `users.auth.example.com`，创建自定义资源，用 schema 拒绝非法输入，并通过 status 子资源更新状态。

**步骤 1 · 创建 CRD**

```yaml [crd-user.yaml]
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: users.auth.example.com
spec:
  group: auth.example.com
  scope: Namespaced
  names:
    kind: User
    plural: users
    singular: user
    shortNames: ["u"]
  versions:
  - name: v1alpha1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            required: ["userID", "groups"]
            properties:
              email:
                type: string
                format: email
              userID:
                type: integer
                minimum: 1
                maximum: 65535
              groups:
                type: array
                items: {type: string}
          status:
            type: object
            properties:
              phase: {type: string}
    additionalPrinterColumns:
    - {name: UserID, type: integer, jsonPath: .spec.userID}
    - {name: Groups, type: string, jsonPath: .spec.groups}
    - {name: Phase, type: string, jsonPath: .status.phase}
    subresources:
      status: {}
```

```bash
kubectl apply -f crd-user.yaml && kubectl wait --for=condition=Established crd/users.auth.example.com --timeout=60s
```

```text
customresourcedefinition.apiextensions.k8s.io/users.auth.example.com created
customresourcedefinition.apiextensions.k8s.io/users.auth.example.com condition met
```

CRD 一注册，API Server 立刻多出一组 REST 端点，`kubectl` 也能识别：

```bash
kubectl api-resources --api-group=auth.example.com
```

```text
NAME    SHORTNAMES   APIVERSION                  NAMESPACED   KIND
users   u            auth.example.com/v1alpha1   true         User
```

```bash
kubectl explain user.spec
```

```text
GROUP:      auth.example.com
KIND:       User
VERSION:    v1alpha1

FIELD: spec <Object>

FIELDS:
  email	<string>
  groups	<[]string> -required-
  userID	<integer> -required-
```

**步骤 2 · 创建自定义资源**

```yaml [user-admin.yaml]
apiVersion: auth.example.com/v1alpha1
kind: User
metadata:
  name: admin
  namespace: default
spec:
  userID: 1
  email: admin@example.com
  groups: ["superusers", "administrators"]
```

```bash
kubectl apply -f user-admin.yaml && kubectl get users
```

```text
NAME    USERID   GROUPS                                PHASE
admin   1        ["superusers","administrators"]
```

表头就是 CRD 里的 `additionalPrinterColumns`；`PHASE` 为空，因为还没有控制器写 status。

**步骤 3 · schema 拒绝非法输入**

```yaml [user-invalid.yaml]
# userID 超出 schema 允许的范围（1–65535），会被 API Server 拒绝
apiVersion: auth.example.com/v1alpha1
kind: User
metadata:
  name: bad
  namespace: default
spec:
  userID: 0
  groups: ["guests"]
```

```bash
kubectl apply -f user-invalid.yaml
```

```text
The User "bad" is invalid: spec.userID: Invalid value: 0: spec.userID in body should be greater than or equal to 1
```

再试一个 schema 里没有定义的字段：

```bash
kubectl patch user admin --type=merge -p '{"spec":{"nickname":"boss"}}'
```

```text
Error from server (BadRequest): .spec.nickname: field not declared in schema
```

kubectl 默认开启严格字段校验（`--validate=strict`），未声明的字段直接报错。这也是原书示例要在 schema 中补上 `email` 字段的原因。

**步骤 4 · 写 status 子资源**

```bash
kubectl patch user admin --subresource=status --type=merge -p '{"status":{"phase":"Active"}}'
```

```bash
kubectl get u admin
```

```text
NAME    USERID   GROUPS                                PHASE
admin   1        ["superusers","administrators"]       Active
```

开启 `subresources.status` 后，对主资源的更新会忽略 status，对 `/status` 的更新会忽略 spec。控制器只写 `/status`，用户只写 spec，两者互不覆盖；同时可以用 RBAC 分别授权（`users` 与 `users/status`）。

### 实验二：用 APIService 接入示例 apiserver

**目标**：部署 Kubernetes 官方的 sample-apiserver，把 `wardle.example.com/v1alpha1` 注册进集群，并通过聚合层访问 `Flunder` 资源。

[`sample-apiserver/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/extension/sample-apiserver) 目录取自 [kubernetes/sample-apiserver](https://github.com/kubernetes/sample-apiserver/tree/master/artifacts/example)，只把需要本地构建的镜像换成了 Kubernetes e2e 测试使用的预构建镜像。

| 文件 | 作用 |
| --- | --- |
| `ns.yaml`、`sa.yaml` | 命名空间 `wardle` 与 ServiceAccount |
| `auth-delegator.yaml` | 绑定 `system:auth-delegator`：允许它把认证请求委托给主 API Server |
| `auth-reader.yaml` | 允许读取 kube-system 中的认证配置（`extension-apiserver-authentication`） |
| `rbac.yaml`、`rbac-bind.yaml` | 访问准入相关资源的权限 |
| `deployment.yaml`、`service.yaml` | 扩展 apiserver 与它自己的 etcd |
| `apiservice.yaml` | 告诉主 API Server：`wardle.example.com/v1alpha1` 的请求转发给 `wardle/api` Service |

**步骤 1 · 部署**

```bash
kubectl apply -f sample-apiserver/ns.yaml && kubectl apply -f sample-apiserver/
```

```bash
kubectl -n wardle rollout status deploy/wardle-server
```

**步骤 2 · 检查聚合注册**

```bash
kubectl get apiservice v1alpha1.wardle.example.com
```

```text
NAME                          SERVICE      AVAILABLE   AGE
v1alpha1.wardle.example.com   wardle/api   True        60s
```

```bash
kubectl api-resources --api-group=wardle.example.com
```

```text
NAME        SHORTNAMES   APIVERSION                    NAMESPACED   KIND
fischers                 wardle.example.com/v1alpha1   false        Fischer
flunders                 wardle.example.com/v1alpha1   true         Flunder
```

**步骤 3 · 创建并读取 Flunder**

```bash
kubectl apply -f sample-apiserver/flunder.yaml && kubectl get flunders
```

```text
NAME               AGE
my-first-flunder   5s
```

这个对象**不在**集群的 etcd 里，而是存在 wardle 命名空间那个独立的 etcd 中：主 API Server 只负责认证、授权，然后把请求代理给扩展 apiserver。对比 CRD：CRD 的数据存在主 etcd 中，由主 API Server 直接处理。

```bash
kubectl get --raw /apis/wardle.example.com/v1alpha1/namespaces/default/flunders | jq -r '.items[].metadata.name'
```

```text
my-first-flunder
```

`AVAILABLE` 为 `False` 时，原因写在 `kubectl get apiservice v1alpha1.wardle.example.com -o yaml` 的 `status.conditions` 中：`ServiceUnavailable` 看 Pod 和 Endpoints，`FailedDiscoveryCheck` 多为 401/403，回头检查两个认证委托绑定。`insecureSkipTLSVerify` 只用于实验，生产应提供 `caBundle`。

### 清理

```bash
kubectl delete -f sample-apiserver/flunder.yaml && kubectl delete -f sample-apiserver/
```

```bash
kubectl delete -f user-admin.yaml && kubectl delete -f crd-user.yaml
```

删除 CRD 会同时删除它的所有自定义资源；删除 APIService 后，聚合进来的资源类型立即从 `kubectl api-resources` 中消失。

### 验证清单

- [ ] CRD 的 `Established` 为 True，`kubectl get users` 显示 UserID、Groups、Phase 三列。
- [ ] `userID: 0` 或缺少 `groups` 的对象被拒绝，错误信息包含 schema 约束。
- [ ] `kubectl patch --subresource=status` 能更新 Phase，且不影响 spec。
- [ ] `kubectl get apiservice v1alpha1.wardle.example.com` 的 Available 为 True。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `no matches for kind "User"` | CRD 未 Established，或请求的 version 未 `served` | 看 CRD conditions 与 versions；确认 group/version 拼写 |
| CRD 创建报 `must have exactly one version marked as storage` | 多个版本都写了 `storage: true`，或一个都没有 | 只保留一个 storage 版本，其余 served 版本配 conversion |
| `kubectl get users` 没有自定义列 | printer columns 写错层级，或 CRD 没重新应用 | 检查 `jsonPath` 是否以 `.spec` 开头；重新 apply 后等 Established |
| status 更新被 spec 覆盖 | 没走 `/status` 子资源，或控制器全量 Update | 用 `--subresource=status`；控制器分开写 spec/status |
| APIService Available=False | Service 无 Endpoints、TLS 校验失败、端口不对 | 看 conditions、Endpoints 与扩展 server 日志 |

## 进阶挑战

1. 给 User CRD 增加 `v1` 版本，配置 conversion webhook，把 `v1alpha1` 的对象无损转换到 `v1`。
2. 用 kubebuilder 写一个最小 User 控制器：创建时生成随机密码写入 Secret，删除时用 finalizer 清理 Secret。
3. 用 `aggregationRule` 把自定义权限聚合进 `edit`，再用 `kubectl auth can-i` 验证普通编辑者获得了新权限。

## 小结

- CRD 用声明式 schema 扩展 API，资源存 etcd；v1 要求 structural schema，status 子资源隔离 spec 与状态。
- Operator 用 reconcile 循环持续逼近期望状态，finalizer 负责删除清理，leader election 防止重复执行。
- 聚合 API 把独立 server 挂到 kube-apiserver 后面，必须解决 TLS、auth-delegator 与 auth-reader 三件事。
- 多 control-plane 依赖统一接入地址、奇数 etcd 与 leader election；stacked etcd 简单，external etcd 更适合大规模集群。

## 延伸阅读

- [CustomResourceDefinition](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/)
- [聚合层与 APIService](https://kubernetes.io/docs/concepts/extend-kubernetes/api-extension/apiserver-aggregation/)
- [Operator 模式](https://kubernetes.io/docs/concepts/extend-kubernetes/operator/)
- [原书第 12 章代码](https://github.com/iKubernetes/Kubernetes_Advanced_Practical_2rd/tree/main/chapter12)
