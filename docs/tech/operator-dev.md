---
level: "L4 · 实战"
difficulty: "进阶"
duration: "90 分钟"
prereq: "CRD、RBAC、Go 基础"
---

# Operator 开发：从 CRD 到可升级的控制器

> 前面讲过 Operator 是什么，这一章把它写出来：用 kubebuilder 生成骨架，定义带 CEL 校验的 CRD，写一个幂等的 Reconcile，处理 finalizer 与 status，用 envtest 验证，再部署到集群并演练升级。读完你能独立交付一个小型 Operator。

::: info 本文清单
完整代码在 [`labs/platform/operator-dev/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/operator-dev)，包括 API 类型、控制器、envtest 用例和示例 CR。
:::

本章的 Operator 管一个 `WebApp`：用户只声明镜像、副本数和端口，控制器负责创建 Deployment、Service，并把访问地址登记到一个共享的 ConfigMap 里。选择这个模型是因为它同时覆盖了三个真实场景：拥有子资源、修改共享资源、需要清理钩子。

## 你将学到

- kubebuilder 的目录结构与每个生成文件的作用
- 怎样设计 spec/status、默认值、CEL 校验和 printer columns
- Reconcile 的四个不变量：幂等、level-triggered、不覆盖他人字段、错误即重试
- ownerReference、`Owns`、finalizer 各自适用的场景
- 用 conditions 和 observedGeneration 表达真实状态，避免空写
- envtest 与 fake client 的分工，以及怎样覆盖默认值与校验
- 部署、打包、CRD 版本升级与 conversion 的顺序

## 为什么需要它

当应用只有“镜像 + 副本”时，Helm 足够。当运维动作需要读集群状态再决定下一步时，Helm 就不够了：例如滚动发布到一半失败要自动回滚、备份要等待数据库主节点就绪、证书要跟随外部 CA 轮换。Operator 把这些判断写成 Go 代码，放进 reconcile 循环，让控制器持续把现实拉向期望。

这也有代价。Operator 是长期运行的服务，需要 RBAC、镜像、升级路径和值班；一旦写错，它会持续和用户争抢字段。判断标准很简单：**如果同一件事用一条 `kubectl apply` 加一次人工确认就能完成，不要写 Operator**。

## 核心概念

### 脚手架生成什么

kubebuilder 生成的是 controller-runtime 的标准骨架，理解每个文件比记住命令更重要：

| 文件 | 作用 |
| --- | --- |
| `PROJECT` | 记录 group、kind、资源与插件的元数据，后续 `create` 命令读它 |
| `main.go` | 组装 scheme、manager、healthz、metrics、leader election |
| `api/<version>/*_types.go` | CRD 的 Go 类型，`+kubebuilder` 标记生成 schema |
| `internal/controller/*.go` | Reconcile 与 `SetupWithManager` |
| `config/crd/`、`config/rbac/` | 由 `make manifests` 生成，不要手改 |
| `config/manager/`、`config/default/` | Deployment 与 Kustomize 组合 |

`main.go` 里的 manager 同时承担五件事：连接 API Server、启动缓存 informer、运行 controller、暴露指标与健康检查、参与 leader 选举。多副本部署时只有 leader 执行 reconcile，其余副本待命，这是 Operator 自身的可用性方案。

### API 设计

spec 只放用户想控制的东西，status 只放控制器观测到的东西。两者用 `subresources.status` 隔开，控制器通过 `/status` 写入，普通更新不会覆盖它。

默认值写在 CRD 里，由 API Server 填充，不要只写在控制器里。CEL 校验同样在 API Server 执行：它不依赖 webhook 进程，不会因为控制器挂掉而放行。

```go [api/v1alpha1/webapp_types.go]
// +kubebuilder:validation:XValidation:rule="!self.image.endsWith(':latest')",message="image 不能使用 latest 标签"
// +kubebuilder:validation:XValidation:rule="self.replicas >= 1 && self.replicas <= 10",message="replicas 必须在 1 到 10 之间"
type WebAppSpec struct {
	Image    string `json:"image"`
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=10
	// +kubebuilder:default=2
	Replicas int32 `json:"replicas,omitempty"`
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=65535
	// +kubebuilder:default=8080
	Port int32 `json:"port,omitempty"`
}
```

printer columns 决定 `kubectl get webapp` 看到什么。把镜像、副本、就绪数、URL 放上去，排障时就不用每次 `-o yaml`。

### Reconcile 的四个不变量

```mermaid
%% title: 一次 Reconcile 的输入与输出
flowchart TB
  watch["watch 事件"]:::frontend --> get["读取当前状态"]:::backend
  get --> diff{"期望与实际<br/>有差异?"}:::security
  diff -->|"是"| apply["创建或 Patch 子资源"]:::messagebus
  diff -->|"否"| status["只更新 status"]:::database
  apply --> status
  status --> requeue{"全部就绪?"}:::security
  requeue -->|"否"| back["RequeueAfter"]:::cloud
```

1. **幂等**：同一份输入执行一次和执行十次结果相同。创建前先 `Get`，存在就走 Patch。
2. **level-triggered**：事件只是触发信号，真正的依据是当前对象。丢事件不会丢状态，重启后全量 list 会补上。
3. **不覆盖他人字段**：控制器只写自己拥有的字段。用 `client.MergeFrom` 做三方合并，避免把 HPA 改过的 `replicas`、API Server 补的默认值抹掉。
4. **错误即重试**：返回 error 让 controller-runtime 按指数退避重新入队；不要自己 `time.Sleep` 轮询。

只有当“暂时失败、过一会再来”是正常路径时才用 `RequeueAfter`，例如等待副本就绪。持续错误必须返回 error，否则会被埋掉。

### 所有权与 finalizer

`SetControllerReference` 写入 ownerReference，`Owns(&Deployment{})` 让子资源变更反向触发父对象调和。子资源被删时，控制器会收到父对象事件并重建它；父对象被删时，垃圾回收器级联删除子资源。

共享资源不能设 controller ownerReference，否则父对象一删就会连带删掉别人也在用的对象。本章的 `webapp-catalog` ConfigMap 由多个 WebApp 共同写入，所以用 finalizer：删除前先移除自己那一行，再放行删除。

`finalizer` 的代价是对象会卡在 `Terminating`。控制器不可用、RBAC 不足或清理逻辑报错时，对象就删不掉；排障入口是 `kubectl get webapp <name> -o json` 里的 `metadata.finalizers`。

### 状态与空写

status 只写观测结果：副本数、URL、conditions、observedGeneration。`observedGeneration` 让用户知道控制器处理到哪一版 spec；conditions 用 `metav1.Condition` 表达 Ready/Progressing，带上 reason 与 message，`kubectl describe` 会直接展示。

每次调和都 `Status().Update` 会制造无意义的写入与 watch 风暴。先比较新旧 status，相等就返回。

### 测试分层

| 层 | 工具 | 覆盖 |
| --- | --- | --- |
| 单元 | fake client | 分支逻辑、Patch 内容、错误路径 |
| 集成 | envtest（真实 apiserver + etcd） | CRD 默认值、CEL、status 子资源、ownerReference |
| 端到端 | kind + 真实控制器 | 部署、滚动更新、故障恢复 |

envtest 不启动 manager 和 webhook，测试直接调用 `Reconcile`。这样既覆盖 API Server 行为，又不用等 informer 同步。

## 动手实验

**环境**：kind v1.37、kubebuilder v4.16、Go 1.24+、Docker。清单位于 `labs/platform/operator-dev/`；实验从空目录开始，最后把清单里的文件替换进脚手架。

### 实验一：生成骨架

**目标**：得到一个能编译、能跑测试的空 Operator。

```bash
mkdir webapp-operator && cd webapp-operator
kubebuilder init --domain example.com --repo github.com/example/webapp-operator --plugins=go/v4
kubebuilder create api --group apps --version v1alpha1 --kind WebApp --resource --controller
```

```text
Writing kustomize manifests for you to edit...
Writing scaffold for you to edit...
api/v1alpha1/webapp_types.go
internal/controller/webapp_controller.go
Update dependencies:
$ go mod tidy
```

```bash
make manifests
go build ./...
```

预期输出（节选）：

```text
/Users/you/webapp-operator/bin/controller-gen ...
go: downloading sigs.k8s.io/controller-runtime ...
```

`make manifests` 把 Go 类型编译成 `config/crd/bases/apps.example.com_webapps.yaml`。CRD 是真正生效的 schema，Go 类型只是它的来源。

### 实验二：定义 API

**目标**：让 `kubectl apply` 能拦住 `latest` 标签和越界副本数。

把清单里的 `api/v1alpha1/webapp_types.go` 和 `groupversion_info.go` 覆盖到脚手架对应位置，然后：

```bash
make generate manifests
make install
```

```bash
kubectl apply -f - <<'EOF'
apiVersion: apps.example.com/v1alpha1
kind: WebApp
metadata:
  name: bad-image
spec:
  image: nginx:latest
EOF
```

```text
The WebApp "bad-image" is invalid: spec: Invalid value: "object": image 不能使用 latest 标签
```

```bash
kubectl apply -f - <<'EOF'
apiVersion: apps.example.com/v1alpha1
kind: WebApp
metadata:
  name: too-many
spec:
  image: nginxinc/nginx-unprivileged:1.27-alpine
  replicas: 20
EOF
```

```text
The WebApp "too-many" is invalid: spec: Invalid value: "object": replicas 必须在 1 到 10 之间
```

再验证默认值和 printer columns：

```bash
kubectl apply -f - <<'EOF'
apiVersion: apps.example.com/v1alpha1
kind: WebApp
metadata:
  name: defaults
spec:
  image: nginxinc/nginx-unprivileged:1.27-alpine
EOF
kubectl get webapp defaults -o jsonpath='{.spec.replicas} {.spec.port}{"\n"}'
```

```text
2 8080
```

默认值来自 CRD schema，不是控制器。把控制器停掉，默认值依然生效。

### 实验三：写控制器

**目标**：调和出 Deployment、Service 和目录登记，并正确处理删除。

把清单里的 `internal/controller/webapp_controller.go` 覆盖进脚手架。核心片段：

```go [internal/controller/webapp_controller.go（节选）]
patch := client.MergeFrom(deploy.DeepCopy())
replicas := app.Spec.Replicas
deploy.Spec.Replicas = &replicas
container.Image = app.Spec.Image
container.Ports[0].ContainerPort = app.Spec.Port
if err := r.Patch(ctx, deploy, patch); err != nil {
	return nil, err
}
```

几个容易写错的地方：

- 先用 `Get` 判断存在，再决定 `Create` 还是 `Patch`；不要用 `CreateOrUpdate` 一把梭，它会把整份对象覆盖成期望值。
- `SetControllerReference` 只能设一个 controller owner；共享的 ConfigMap 改用 finalizer。
- Ready 条件要同时看 `observedGeneration`、`readyReplicas`、`updatedReplicas`。只看 ready 会把卡在滚动更新中间的状态误判为就绪。
- 未就绪时返回 `RequeueAfter: 30s`，让状态自然刷新；就绪后不轮询。

### 实验四：envtest 验证

**目标**：在真实 API Server 上验证默认值、CEL、ownerReference 和 status。

```bash
make test
```

```text
ok  	github.com/example/webapp-operator/internal/controller	42.318s
```

envtest 覆盖三件 fake client 覆盖不了的事：CRD 默认值、CEL 校验、status 子资源。清单里的测试还会断言：

- `Deployment` 的 ownerReference 指向 `WebApp`；
- `Service` 端口与 spec 一致；
- 第一次调和后 Ready 为 `False/DeploymentProgressing`；
- 第二次调和不再产生 Patch（比较 resourceVersion）。

二进制缺失时 `make test` 会提示 `unable to start control plane`，先跑 `make envtest` 或 `setup-envtest use -p path`。

### 实验五：部署到 kind

**目标**：在真实集群里看到 `kubectl get webapp` 和滚动更新。

```bash
kind create cluster --name operator-lab --image kindest/node:v1.37.0
make docker-build IMG=webapp-operator:v0.1.0
kind load docker-image webapp-operator:v0.1.0 --name operator-lab
make deploy IMG=webapp-operator:v0.1.0
kubectl -n webapp-operator-system rollout status deploy/webapp-operator-controller-manager --timeout=120s
```

```bash
kubectl apply -f config/samples/apps_v1alpha1_webapp.yaml
kubectl get webapp
```

```text
NAME            IMAGE                                          REPLICAS   READY   URL
webapp-sample   nginxinc/nginx-unprivileged:1.27-alpine        2                  0
```

等 30 秒左右再看：

```bash
kubectl get webapp webapp-sample
kubectl describe webapp webapp-sample | sed -n '/Status:/,/Events:/p'
```

```text
  Conditions:
    Last Transition Time:   ...
    Message:                2/2 副本就绪，滚动更新完成
    Reason:                 DeploymentReady
    Status:                 True
    Type:                   Ready
  Ready Replicas:           2
  URL:                      http://webapp-sample.default.svc.cluster.local:8080
```

```bash
kubectl get deploy webapp-sample -o jsonpath='{.metadata.ownerReferences[0].kind}{"\n"}'
kubectl get cm webapp-catalog -o jsonpath='{.data.webapp-sample}{"\n"}'
```

```text
WebApp
http://webapp-sample.default.svc.cluster.local:8080
```

### 实验六：故障演练

**目标**：确认控制器面对删除、漂移和非法输入时的行为。

**演练 1 · 删掉子资源**

```bash
kubectl delete deploy webapp-sample
kubectl get deploy webapp-sample
```

```text
deployment.apps "webapp-sample" deleted
NAME            READY   UP-TO-DATE   AVAILABLE   AGE
webapp-sample   2/2     2            2           8s
```

`Owns` 让 Deployment 的删除事件进入队列，控制器重建它。

**演练 2 · 手工改镜像**

```bash
kubectl set image deploy/webapp-sample webapp=nginxinc/nginx-unprivileged:1.26-alpine
sleep 5
kubectl get deploy webapp-sample -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

```text
nginxinc/nginx-unprivileged:1.27-alpine
```

控制器把被外部改动的字段拉回 spec。这也说明：不要用它管别人也会改的字段。

**演练 3 · 非法更新**

```bash
kubectl patch webapp webapp-sample --type merge -p '{"spec":{"replicas":30}}'
```

```text
The WebApp "webapp-sample" is invalid: spec: Invalid value: "object": replicas 必须在 1 到 10 之间
```

**演练 4 · finalizer 卡住**

```bash
kubectl delete webapp webapp-sample --wait=false
kubectl get webapp webapp-sample
```

```text
NAME            IMAGE   REPLICAS   READY   URL
webapp-sample   ...     ...        ...     ...
```

对象带 `deletionTimestamp` 时会先清理目录登记，再移除 finalizer。控制器不可用时对象会一直停在这里；恢复控制器即可，紧急情况下手工 `kubectl patch webapp webapp-sample -p '{"metadata":{"finalizers":null}}' --type=merge`，但要先确认外部资源已经清掉。

### 实验七：升级与交付

**目标**：把 v1alpha1 平滑升到 v1beta1，并了解交付形态。

1. **加版本**：`kubebuilder create api --group apps --version v1beta1 --kind WebApp`，把 `v1beta1` 标记为 `storage: true`，旧版本通过 conversion 转换。
2. **conversion**：字段只增不改时用 `None` 转换即可；改了语义就必须写 webhook conversion，并在 CRD 里配 `caBundle`。转换必须双向可逆，否则回滚后数据丢失。
3. **升级顺序**：先装新 CRD（保留两个版本）→ 升级控制器 → 迁移客户端 → 最后移除 v1alpha1。反过来会让旧 CRD 拒绝新控制器的写入。
4. **交付**：`make deploy` 用 Kustomize；要发 Helm Chart 时把 `config/default` 渲染结果放进 `templates/`，CRD 放 `crds/`（Helm 不会升级 `crds/` 里的 CRD，升级要单独 `kubectl apply`）。企业内分发可用 OLM 的 `ClusterServiceVersion`。
5. **运行参数**：`--leader-elect` 默认开启，多副本时靠 Lease 选主；`--metrics-bind-address` 与 `--health-probe-bind-address` 要按监控与探针配置调整。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `no matches for kind "WebApp"` | CRD 没装或版本不对 | `kubectl get crd webapps.apps.example.com`，重跑 `make install` |
| 控制器报 `forbidden` | RBAC 标记没重新生成 | `make manifests` 后重新 `make deploy` |
| status 一直为空 | 忘了 `subresources.status` 或用 `Update` 写 status | 检查 CRD 与 `Status().Update` |
| 调和循环特别频繁 | 每次都写 status，制造新事件 | 先比较新旧 status 再写 |
| `the object has been modified` | 用 Update 覆盖了别人刚写的版本 | 改用 Patch 或带重试的 Update |
| 删除一直 `Terminating` | finalizer 清理失败或控制器不在 | 看控制器日志与 RBAC，确认外部资源 |
| envtest 起不来 | 测试二进制缺失 | `setup-envtest use -p path` 或 `make envtest` |
| CRD 更新后字段丢失 | 只改了 Go 类型没重新生成 | `make generate manifests` 并核对 `config/crd` |

## 进阶挑战

1. 给 `WebApp` 加 defaulting webhook，把 `port` 按镜像类型补成 8080 或 8443，并用 cert-manager 注入证书。
2. 增加 `Paused` 字段：为 true 时停止调和但不删除子资源，观察 ObservedGeneration 的行为。
3. 用 `controller-runtime` 的 `Watches` 监听 ConfigMap 变化，实现配置热更新。
4. 给 Operator 加 e2e：kind 集群里跑 `make deploy`，断言滚动更新期间 Ready 会短暂变 False。
5. 把 CRD 升到 v1beta1 并写 conversion webhook，验证新旧版本往返不丢字段。

## 小结

- Operator 的成本是长期运行的控制器、RBAC 和升级路径；只在需要“读状态再决策”时引入。
- CRD 负责 schema、默认值与 CEL 校验，控制器负责把现实拉向期望。
- Reconcile 必须幂等、以当前状态为准、只动自己的字段、失败就重试。
- ownerReference 管级联删除，finalizer 管共享资源清理；两者不要混用。
- status 表达真实状态，先比较再写，避免空写制造事件风暴。
- 升级先 CRD 后控制器，版本转换必须可逆。

## 延伸阅读

- [Kubernetes 系统扩展：CRD、聚合 API 与 Operator](../platform/extension)：概念与 API 机制
- [平台工程与多集群](platform-engineering)：Operator 在平台能力中的位置
- [Helm 与包管理](../delivery/helm)：把 Operator 打成 Chart
- [Kubebuilder Book](https://book.kubebuilder.io/)
- [controller-runtime 文档](https://pkg.go.dev/sigs.k8s.io/controller-runtime)
- [Operator SDK](https://sdk.operatorframework.io/)
- [Operator Lifecycle Manager](https://olm.operatorframework.io/)
