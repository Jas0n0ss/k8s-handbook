---
level: "L3 · 平台"
difficulty: "进阶"
duration: "65 分钟"
prereq: "RBAC、准入控制、Pod Security"
verified: "2026-12 · v1.37.0 · kind（CI 冒烟）"
---

# 原生准入策略：ValidatingAdmissionPolicy 与 MutatingAdmissionPolicy

> 准入策略一直是 webhook 的天下：部署一个服务、发证书、保可用性，再把 `failurePolicy` 调对。Kubernetes 把这件事收回到 apiserver 内部：ValidatingAdmissionPolicy 做校验，MutatingAdmissionPolicy 做变更，规则用 CEL 写，不依赖任何外部进程。这一章把两类策略的写法、参数、审计和灰度讲清楚。

## 你将学到

- 原生策略在准入链上的位置，以及它和 webhook、PSA、Kyverno 的分工
- Policy、Binding、参数三件套的职责划分与复用方式
- CEL 校验表达式、`messageExpression`、`reason` 与 `auditAnnotations` 的写法
- `validationActions` 的 Deny / Warn / Audit 三种结果，以及 `failurePolicy` 的取舍
- MutatingAdmissionPolicy 的 `applyConfiguration`、`reinvocationPolicy` 与执行顺序
- 用 `--dry-run=server` 做 CI 预检，用指标观察策略命中
- 上线顺序、灰度、止血和常见报错

## 为什么需要它

webhook 能做的事更多，但成本也更高：它是一条独立服务，要证书、要可用性、要处理 apiserver 到 webhook 的网络；`failurePolicy: Fail` 时服务挂掉会让整个集群的写操作失败，改成 `Ignore` 又会在故障时静默放行。

原生策略把校验放进 apiserver 进程：

- 没有独立服务，不涉及证书和网络跳转，延迟低；
- 规则是 CEL，编译期就能发现语法错误，执行有成本预算；
- 策略对象本身可被 RBAC、审计、GitOps 管理，删除 binding 就能止血；
- 校验与变更都在 apiserver 内完成，不受 webhook 超时与重试影响。

代价是 CEL 的表达能力有限：不能发外部请求、不能读集群其他对象（除参数对象外）、不能做复杂字符串处理。需要“查外部系统”或“生成资源”时，仍然用 webhook 或 Kyverno。

## 核心概念

### 在准入链上的位置

```mermaid
%% title: 一个写请求经过的准入阶段
flowchart LR
  req["kubectl / 客户端"]:::external --> mutate["变更：mutating webhook<br/>MutatingAdmissionPolicy"]:::backend
  mutate --> validate["校验：schema · PSA<br/>ValidatingAdmissionPolicy"]:::security
  validate --> etcd[("etcd")]:::database
```

变更阶段把对象改成最终形态，校验阶段只读判断。MutatingAdmissionPolicy 与 mutating webhook 同处变更阶段，webhook 先执行，MAP 在后；`reinvocationPolicy: IfNeeded` 允许 MAP 在后续 webhook 改动对象后再次执行。

校验阶段包含 schema 检查、Pod Security、ValidatingAdmissionPolicy 与 validating webhook；它们之间的先后不保证，不要依赖某一条策略一定先执行。任何一步拒绝，请求都不会落库。

### 三件套：Policy、Binding、参数

```mermaid
%% title: 策略与绑定、参数的关系
flowchart TB
  policy[("ValidatingAdmissionPolicy<br/>或 MutatingAdmissionPolicy")]:::database
  binding["Binding<br/>圈定范围与动作"]:::security
  params[("参数对象<br/>ConfigMap / CRD")]:::database
  workload["命名空间里的工作负载"]:::cloud
  binding -->|"policyName"| policy
  binding -->|"paramRef"| params
  binding -->|"matchResources"| workload
```

Policy 只写“怎么判断”，Binding 只写“对谁生效、命中后怎么办”。一个 Policy 可以被多个 Binding 复用：开发命名空间只 Warn，生产命名空间 Deny。

参数对象让策略可配置。`paramKind` 声明参数类型（ConfigMap 或自定义 CRD），Binding 的 `paramRef` 指向具体对象，还可以用 `parameterNotFoundAction` 决定参数缺失时是放行还是拒绝——生产环境应选 `Deny`，避免策略静默失效。

### 校验表达式

```yaml [20-require-resources.yaml（节选）]
variables:
  - name: allContainers
    expression: >-
      object.spec.containers + (has(object.spec.initContainers) ? object.spec.initContainers : [])
validations:
  - expression: |
      variables.allContainers.all(c,
        has(c.resources) && has(c.resources.requests) &&
        'cpu' in c.resources.requests && 'memory' in c.resources.requests &&
        has(c.resources.limits) && 'cpu' in c.resources.limits && 'memory' in c.resources.limits)
    message: "容器必须设置 requests.cpu、requests.memory、limits.cpu 和 limits.memory。"
    reason: Forbidden
```

几条规则：

- 可选字段先 `has()` 再访问。`object.spec.initContainers` 不存在时是 null，直接和 list 相加会报错。
- `variables` 只求值一次，多个 validation 共用，能降低 CEL 成本。
- `reason` 决定 HTTP 状态码：`Forbidden` 是 403，默认 `Invalid` 是 422。对“策略拒绝”用 403 更符合语义。
- `messageExpression` 可以拼接动态信息，例如把违规的容器名带出来；`message` 保持稳定，便于告警去重。
- `matchConditions` 用 CEL 缩小求值范围，最多 64 条，表达式出错时该条策略不参与匹配。

### validationActions 与 failurePolicy

| 动作 | 结果 | 适用 |
| --- | --- | --- |
| `Deny` | 拒绝请求，返回 `reason` 对应状态码 | 安全红线 |
| `Warn` | 放行，客户端收到 warning | 灰度、迁移期 |
| `Audit` | 放行，写审计注解 | 观察存量、生成基线 |

同一个 Binding 可以同时配 `Warn` 和 `Audit`。`Audit` 依赖 apiserver 开启审计日志；没开审计时它不产生可见输出，只剩指标。

`failurePolicy` 管的是“策略本身执行失败”：参数取不到、CEL 求值出错、超出成本预算。`Fail` 会拒绝请求，`Ignore` 放行。安全策略选 `Fail`，但必须配合 `parameterNotFoundAction: Deny` 和参数对象的 GitOps 管理，否则一个误删的 ConfigMap 就能让全集群写入失败。

### MutatingAdmissionPolicy

```yaml [40-require-team-label.yaml（节选）]
mutations:
  - patchType: ApplyConfiguration
    applyConfiguration:
      expression: |
        Object{
          metadata: Object.metadata{labels: {"team": "policy-lab"}},
          spec: Object.spec{
            securityContext: Object.spec.securityContext{
              seccompProfile: Object.spec.securityContext.seccompProfile{type: "RuntimeDefault"}
            }
          }
        }
```

`applyConfiguration` 用 CEL 的 `Object{}` 构造一份 server-side apply 配置，语义是合并而不是覆盖：只写想设置的字段，其余保持不动。`matchConditions` 用来避免覆盖已有值，例如只在没有 `team` 标签时补默认值。

MAP 没有 `validationActions`，Binding 只负责圈定范围。它的 `reinvocationPolicy` 默认 `Never`，意思是每个请求只执行一次；被后续 webhook 改写后需要再执行时设 `IfNeeded`。

### 与 PSA、Kyverno 的分工

| 能力 | PSA | 原生策略 | Kyverno / Gatekeeper |
| --- | --- | --- | --- |
| 部署成本 | 内置，打标签即用 | 内置，无需组件 | 独立控制器 + webhook |
| 表达能力 | 固定三档 | CEL，无外部调用 | 完整策略语言 |
| 变更资源 | 不支持 | 支持（MAP） | 支持 |
| 生成资源 | 不支持 | 不支持 | 支持 |
| 适合 | 命名空间基线 | 组织级校验与默认值 | 复杂策略、跨资源生成 |

实践顺序：先用 PSA 把命名空间压到 baseline/restricted，再用原生策略补组织规则（镜像仓库、标签、资源配额约定），最后才考虑 Kyverno 这类完整引擎。

## 动手实验

**环境**：kind v1.37（`kind create cluster --name policy-lab --image kindest/node:v1.37.0`），清单位于 `labs/security/admission-policy/`。所有策略都用 v1 API：ValidatingAdmissionPolicy 自 1.30 GA，MutatingAdmissionPolicy 自 1.36 GA 并默认开启。

### 实验一：要求资源声明

**目标**：没有 requests/limits 的 Pod 在 `policy-lab` 里创建失败。

```bash
cd k8s-handbook/labs/security/admission-policy
kubectl apply -f 00-namespace.yaml -f 10-params.yaml
kubectl apply -f 20-require-resources.yaml -f 21-binding.yaml
```

```text
namespace/policy-lab created
configmap/policy-params created
validatingadmissionpolicy.admissionregistration.k8s.io/require-resources created
validatingadmissionpolicy.admissionregistration.k8s.io/deny-host-access created
validatingadmissionpolicybinding.admissionregistration.k8s.io/require-resources-binding created
validatingadmissionpolicybinding.admissionregistration.k8s.io/deny-host-access-binding created
```

```bash
kubectl -n policy-lab run no-resources --image=registry.k8s.io/pause:3.10 --restart=Never
```

```text
Error from server (Forbidden): pods "no-resources" is forbidden: ValidatingAdmissionPolicy
'require-resources' with binding 'require-resources-binding' denied request:
容器必须设置 requests.cpu、requests.memory、limits.cpu 和 limits.memory。
```

补上资源就能通过：

```bash
kubectl -n policy-lab run with-resources --image=registry.k8s.io/pause:3.10 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"with-resources","image":"registry.k8s.io/pause:3.10","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
```

```text
pod/with-resources created
```

这条策略只对 Pod 生效，因此 Deployment 的 Pod 模板会在创建 Pod 时才被拦住。策略写了 `reason: Forbidden`，所以是 403；去掉 reason 会变成 422 `Invalid`。

### 实验二：镜像标签与仓库白名单

**目标**：`latest`、无 tag、非白名单仓库三种镜像都被拒绝。

```bash
kubectl apply -f 30-deny-latest.yaml -f 31-binding.yaml
kubectl -n policy-lab run latest-tag --image=registry.k8s.io/pause:latest --restart=Never --overrides='{"spec":{"containers":[{"name":"latest-tag","image":"registry.k8s.io/pause:latest","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
```

```text
Error from server (Forbidden): pods "latest-tag" is forbidden: ValidatingAdmissionPolicy
'deny-latest-tag' with binding 'deny-latest-tag-binding' denied request:
镜像必须带明确版本标签，不能用 latest，也不能省略标签。
```

```bash
kubectl -n policy-lab run bad-registry --image=docker.io/library/busybox:1.36 --restart=Never --overrides='{"spec":{"containers":[{"name":"bad-registry","image":"docker.io/library/busybox:1.36","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
```

```text
Error from server (Forbidden): pods "bad-registry" is forbidden: ValidatingAdmissionPolicy
'allowed-registries' with binding 'allowed-registries-binding' denied request:
镜像不在白名单仓库内，可用前缀见 policy-lab/policy-params 的 allowedRegistries。
```

白名单来自参数对象，改 ConfigMap 不需要改 Policy：

```bash
kubectl -n policy-lab patch configmap policy-params --type merge \
  -p '{"data":{"allowedRegistries":"registry.k8s.io/,docker.io/,ghcr.io/,harbor.home.arpa/"}}'
```

再创建同一个 Pod 就会通过。参数是热读取的，通常几秒内生效；如果没变化，检查 Binding 的 `paramRef.parameterNotFoundAction` 与参数对象是否在同一个命名空间。

### 实验三：禁止宿主资源

**目标**：hostPath、hostNetwork、privileged 三种逃逸面被统一拦截。

```bash
kubectl -n policy-lab apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: hostpath
spec:
  containers:
    - name: app
      image: registry.k8s.io/pause:3.10
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {cpu: 50m, memory: 32Mi}
      volumeMounts:
        - {name: host, mountPath: /host}
  volumes:
    - name: host
      hostPath: {path: /}
EOF
```

```text
Error from server (Forbidden): pods "hostpath" is forbidden: ValidatingAdmissionPolicy
'deny-host-access' with binding 'deny-host-access-binding' denied request: 不允许 hostPath 卷。
```

同样的 binding 也覆盖 `hostNetwork: true` 和 `privileged: true`。注意 `privileged` 的 Pod 会被 PSA 先拦一次（如果命名空间开了 restricted），两层的报错不同，定位时先看是哪一层。

### 实验四：MutatingAdmissionPolicy 补默认值

**目标**：新 Pod 自动带上 `team` 标签和 `RuntimeDefault` seccomp。

```bash
kubectl apply -f 40-require-team-label.yaml -f 41-binding.yaml
kubectl -n policy-lab run map-demo --image=registry.k8s.io/pause:3.10 --restart=Never --overrides='{"spec":{"containers":[{"name":"map-demo","image":"registry.k8s.io/pause:3.10","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
kubectl -n policy-lab get pod map-demo -o jsonpath='{.metadata.labels.team} {.spec.securityContext.seccompProfile.type}{"\n"}'
```

```text
policy-lab RuntimeDefault
```

已经有 `team` 标签的 Pod 不会被覆盖，`matchConditions` 起的就是这个作用：

```bash
kubectl -n policy-lab run map-keep --image=registry.k8s.io/pause:3.10 --restart=Never --labels=team=payments --overrides='{"spec":{"containers":[{"name":"map-keep","image":"registry.k8s.io/pause:3.10","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
kubectl -n policy-lab get pod map-keep -o jsonpath='{.metadata.labels.team}{"\n"}'
```

```text
payments
```

`Object{}` 是合并语义，只写 `team` 不会清掉其他标签。要删字段得显式写空值，这属于少见场景，写之前先确认客户端不会因此拿到意外状态。

### 实验五：只告警不拦截

**目标**：观察 Warn 的客户端输出，理解 Audit 与 Deny 的区别。

```bash
kubectl apply -f 50-audit-only.yaml -f 51-binding.yaml
kubectl -n policy-lab run no-owner --image=registry.k8s.io/pause:3.10 --restart=Never --overrides='{"spec":{"containers":[{"name":"no-owner","image":"registry.k8s.io/pause:3.10","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"50m","memory":"32Mi"}}}]}}'
```

```text
Warning: Pod 缺少 owner 标签，只告警和记录，不拦截。
pod/no-owner created
```

`Warn` 的结果会出现在客户端和审计事件里；`Audit` 只写审计注解，需要 apiserver 开启 audit log 才能看到，注解键是 `validation.policy.admission.k8s.io/validation_failure`。灰度期先用 `Warn` + `Audit` 跑一周，确认误报率再切 `Deny`。

### 实验六：跑测试矩阵

**目标**：一次覆盖 9 个对象，确认策略组合没有相互放行。

```bash
kubectl apply -f 60-bad-pods.yaml 2>&1 | grep -E 'created|forbidden|Warning' | sed 's/^/  /'
```

| 对象 | 结果 | 触发策略 |
| --- | --- | --- |
| `no-resources` | 拒绝 | require-resources |
| `latest-tag` | 拒绝 | deny-latest-tag |
| `no-tag` | 拒绝 | deny-latest-tag |
| `bad-registry` | 拒绝 | allowed-registries |
| `hostpath-vol` | 拒绝 | deny-host-access |
| `host-network` | 拒绝 | deny-host-access |
| `privileged` | 拒绝 | deny-host-access |
| `no-owner` | 创建 + warning | audit-require-owner |
| `good` | 创建 | — |

多个策略同时命中时，第一个拒绝的生效，报错里会带策略名与 binding 名，按这个名字反查即可。

### 实验七：CI 预检与观测

**目标**：在合并前发现问题，在上线后看到命中量。

CI 里用 server-side dry-run，策略照常求值，但对象不落库：

```bash
kubectl apply --dry-run=server -f 60-bad-pods.yaml
```

它会把坏 Pod 全部拦下，适合放在流水线的 manifest 校验步骤。`--dry-run=client` 不经过 apiserver，验不出策略。

命中情况看 apiserver 指标：

```bash
kubectl get --raw /metrics | grep -E 'validating_admission_policy_check_total|mutating_admission_policy' | head
```

```text
apiserver_validating_admission_policy_check_total{enforcement_action="deny",error_type="",policy="require-resources",policy_binding="require-resources-binding"} 3
```

`error_type` 里出现 `out_of_budget` 说明 CEL 超出成本预算，通常是遍历了过大的列表或写了高复杂度正则，先简化表达式而不是调大预算。

### 实验八：止血与回滚

**目标**：策略写错时不阻塞业务。

1. **先删 Binding**：策略对象保留，规则不再生效。这是最快的止血方式，VAP 与 MAP 的 binding 都不受策略自身约束。
2. **改 action**：把绑定里的 `Deny` 换成 `Warn`，保留观测。
3. **回滚参数**：参数对象是 ConfigMap 时，回滚 Git 里的清单即可；用 CRD 参数时注意旧字段兼容。
4. **验证**：`kubectl apply --dry-run=server` 跑一遍正常清单，确认没有误伤。

```bash
kubectl delete -f 21-binding.yaml
kubectl -n policy-lab run recovery-test --image=registry.k8s.io/pause:3.10 --restart=Never
```

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 策略创建成功但不生效 | 没有 Binding，或 namespaceSelector 不匹配 | `kubectl get validatingadmissionpolicybinding -o yaml` |
| 报 `no such key` / `no such overload` | CEL 访问了不存在的字段 | 可选字段先 `has()`，列表先判空 |
| 全集群写入失败 | `failurePolicy: Fail` + 参数对象被删 | 恢复参数对象，或先删 Binding 止血 |
| 策略把 apiserver 自己拦住 | 误匹配了 `kube-system` 或 CRD | 收紧 `matchConstraints` 与 `namespaceSelector` |
| MAP 改了对象但没看到 | 被后续 webhook 覆盖，或 reinvocation 为 Never | 设 `reinvocationPolicy: IfNeeded`，检查 webhook 顺序 |
| 告警里没有审计注解 | 审计日志未开启 | 开启 apiserver audit，或改用 Warn |
| `denied request` 但不知哪条规则 | 报错只带策略名 | 用 `message` 区分规则，命名上带上策略用途 |
| 400 `Invalid` 而不是 403 | validation 没写 `reason` | 需要 403 时写 `reason: Forbidden` |

## 进阶挑战

1. 用 CRD 做参数，实现“按环境分级”的镜像白名单，并验证参数缺失时 `Deny` 生效。
2. 写一条策略，要求带 `team` 标签的 Pod 必须在对应命名空间有 ResourceQuota。
3. 给 MAP 加 `reinvocationPolicy: IfNeeded`，与一个注入 sidecar 的 mutating webhook 联调，观察执行顺序。
4. 把策略包放进 Argo CD，实现“改 Git 即改策略”，并演练一次 binding 级回滚。
5. 用 `apiserver_validating_admission_policy_check_duration_seconds` 对比策略数量与 API 延迟，找到成本拐点。

## 小结

- 原生策略把校验与变更放进 apiserver：没有独立服务，也没有证书和网络依赖。
- Policy 写规则，Binding 圈范围与动作，参数对象提供可变配置。
- 可选字段先 `has()`，`reason` 决定 403 还是 422，`matchConditions` 控制求值范围。
- Deny 用于红线，Warn 与 Audit 用于灰度；`failurePolicy` 要和参数管理一起设计。
- MAP 用 applyConfiguration 做合并变更，注意与 webhook 的先后顺序。
- 上线先审计、再告警、最后拒绝；止血第一步是删 Binding。

## 延伸阅读

- [Validating Admission Policy](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/)
- [Mutating Admission Policy](https://kubernetes.io/docs/reference/access-authn-authz/mutating-admission-policy/)
- [CEL 在 Kubernetes 中的使用](https://kubernetes.io/docs/reference/using-api/cel/)
- [认证与安全](../core/security)：准入链与 Pod Security
- [Kyverno：策略即代码](kyverno-lab)：需要生成资源或复杂表达式时
- [策略、密钥与供应链安全](policy-secrets)：策略在整条链路中的位置
