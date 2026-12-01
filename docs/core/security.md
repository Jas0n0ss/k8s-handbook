---
level: "L2 · 核心"
difficulty: "进阶"
duration: "55 分钟"
prereq: "架构与对象模型、网络"
---

# 认证与安全

> Kubernetes 的安全模型是分层的：先证明你是谁，再判断你能做什么，最后在准入阶段拦截不合规的请求。任何一层缺失，后面的隔离都不可靠。

## 你将学到

- 认证、授权、准入、审计四层模型
- 用户与 ServiceAccount 的区别
- RBAC 的 Role / ClusterRole / Binding 与最小权限
- SecurityContext 与 Pod Security Standards
- 用 CSR API 手工签发客户端证书
- 用 ResourceQuota、LimitRange 与准入 Webhook 做命名空间级策略
- Secret、NetworkPolicy、镜像安全的基本边界

## 四层模型

```mermaid
%% title: API 请求的三道关卡
flowchart LR
  u("<b>请求</b>"):::external
  authn("<b>认证</b><br/>你是谁"):::security
  authz("<b>授权</b><br/>你能做什么"):::security
  adm("<b>准入</b><br/>请求是否合规"):::security
  exec[("<b>持久化 / 执行</b><br/>写入 etcd")]:::database
  audit("<b>审计日志</b>"):::messagebus
  u --> authn
  authn --> authz
  authz --> adm
  adm --> exec
  exec --> audit
```

> 图：API Server 的请求处理链。任何一层拒绝，请求都不会落库。

| 层 | 解决的问题 | 常见机制 |
| --- | --- | --- |
| 认证 | 身份是否可信 | 客户端证书、Bearer Token、OIDC、Webhook |
| 授权 | 是否有权限 | RBAC、ABAC、Node、Webhook |
| 准入 | 是否符合策略 | Mutating / Validating Webhook、PSA、配额 |
| 审计 | 谁做了什么 | Audit Policy + 后端 |

## 用户与 ServiceAccount

| 维度 | 普通用户 | ServiceAccount |
| --- | --- | --- |
| 管理方式 | 外部（证书 / OIDC） | Kubernetes 对象 |
| 作用范围 | 集群 | 命名空间 |
| 用途 | 人 | Pod 内的进程 |
| 凭证 | kubeconfig | 自动挂载的 Token / 投影卷 |

Kubernetes 不存储普通用户对象。你用证书或 OIDC 登录，API Server 只认证书里的 CN/O 或 Token 里的 claims。

查看当前身份：

```bash
kubectl auth whoami
kubectl config view --minify
```

### ServiceAccount

```yaml [serviceaccount.yaml]
apiVersion: v1
kind: ServiceAccount
metadata:
  name: reader
  namespace: demo
automountServiceAccountToken: false
```

Pod 使用：

```yaml
spec:
  serviceAccountName: reader
  automountServiceAccountToken: false
```

最佳实践：

- 每个应用一个 SA，不要共用 `default`；
- 不需要访问 API 的应用关闭自动挂载；
- 需要 Token 时用投影卷，设置过期时间与 audience。

## RBAC

RBAC 由四个对象组成：

| 对象 | 作用域 | 作用 |
| --- | --- | --- |
| Role | namespace | 定义一组权限 |
| ClusterRole | 集群 | 定义集群级权限，或可复用的权限集 |
| RoleBinding | namespace | 把 Role/ClusterRole 绑给主体 |
| ClusterRoleBinding | 集群 | 把 ClusterRole 绑给主体 |

```yaml [rbac.yaml]
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: pod-reader
  namespace: demo
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: pod-reader-binding
  namespace: demo
subjects:
  - kind: ServiceAccount
    name: reader
    namespace: demo
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: pod-reader
```

验证：

```bash
kubectl auth can-i get pods -n demo \
  --as=system:serviceaccount:demo:reader
kubectl auth can-i delete pods -n demo \
  --as=system:serviceaccount:demo:reader
kubectl auth can-i --list -n demo \
  --as=system:serviceaccount:demo:reader
```

### 常用 verbs

| verb | 含义 |
| --- | --- |
| `get` | 读取单个资源 |
| `list` | 列出资源 |
| `watch` | 监听变化 |
| `create` | 创建 |
| `update` | 更新 |
| `patch` | 局部更新 |
| `delete` | 删除 |
| `deletecollection` | 批量删除 |

`get` 与 `list` 是不同权限。只给 `get` 时，`kubectl get pods`（列表）仍会被拒绝。

### 最小权限原则

- 优先用 Role，不用 ClusterRoleBinding；
- 不要给 `*` 资源或 `*` verbs；
- 需要读日志时单独给 `pods/log`；
- 定期审计 `system:masters`、`cluster-admin` 的绑定；
- 用 `kubectl auth reconcile` 管理 RBAC 变更。

::: warning cluster-admin 不是万能钥匙

给应用绑定 `cluster-admin`，等于把整个集群交给它。一旦容器被攻破，攻击者可以直接创建特权 Pod、读取所有 Secret。生产环境应使用命名空间级 Role。
:::

## SecurityContext

Pod 级与容器级的安全配置：

```yaml [secure-pod.yaml]
# 满足 Pod Security Standards「restricted」级别的 Pod
# 官方 nginx 镜像需要 root 绑定 80 端口，这里改用 nginx-unprivileged（监听 8080，可以非 root 运行）
apiVersion: v1
kind: Pod
metadata:
  name: secure-demo
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 3000
    fsGroup: 2000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: app
      image: nginxinc/nginx-unprivileged:1.27-alpine
      ports:
        - containerPort: 8080
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      volumeMounts:
        - name: tmp
          mountPath: /tmp          # pid 文件和各类缓存都写在 /tmp
  volumes:
    - name: tmp
      emptyDir: {}
```

| 字段 | 作用 | 建议 |
| --- | --- | --- |
| `runAsNonRoot` | 禁止 root 用户 | 开启 |
| `allowPrivilegeEscalation` | 禁止提权 | false |
| `readOnlyRootFilesystem` | 根文件系统只读 | 开启，需挂可写目录 |
| `capabilities.drop` | 去掉 Linux capabilities | 至少 drop ALL |
| `seccompProfile` | 系统调用过滤 | RuntimeDefault |

## Pod Security Standards

Kubernetes 内置三档 Pod 安全标准：

| 级别 | 限制 | 适用 |
| --- | --- | --- |
| `privileged` | 几乎不限制 | 系统组件 |
| `baseline` | 禁止特权、hostNetwork 等 | 一般业务 |
| `restricted` | 强制非 root、只读根、drop caps | 高安全业务 |

用命名空间标签启用：

```bash
kubectl label namespace demo \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/audit=restricted \
  pod-security.kubernetes.io/warn=restricted
```

`enforce` 拒绝不合规 Pod，`audit` 记录，`warn` 返回警告。已有 Pod 不会因为打标签而被删除，但重建时会受限。

## 准入控制与 Dashboard

认证回答“你是谁”，授权回答“你能做什么”，准入控制则回答“这个请求是否允许落库”。它位于授权之后、持久化之前，是集群策略的最后一道闸门。

### 准入链

一个写请求通常经过：

1. **Mutating Admission**：修改请求，例如注入 sidecar、补默认资源、加标签；
2. **Object Schema Validation**：字段类型、必填项、枚举值；
3. **Validating Admission**：只读校验，例如配额、安全标准、镜像白名单；
4. **持久化到 etcd**。

内置准入控制器包括 `ServiceAccount`、`LimitRanger`、`ResourceQuota`、`PodSecurity`、`DefaultStorageClass` 等。外部策略通常通过 `MutatingWebhookConfiguration` / `ValidatingWebhookConfiguration` 接入，例如 Kyverno、OPA Gatekeeper、cert-manager。

Kubernetes 1.30+ 还提供 **ValidatingAdmissionPolicy**（CEL），不依赖外部 Webhook 就能表达“禁止 latest 标签”“必须设置 resources”等策略。

### 实验：ResourceQuota 与 LimitRange

```yaml [quota-and-limitrange.yaml]
apiVersion: v1
kind: ResourceQuota
metadata:
  name: demo-quota
  namespace: demo
spec:
  hard:
    pods: "2"
    requests.cpu: "1"
    requests.memory: 1Gi
---
apiVersion: v1
kind: LimitRange
metadata:
  name: demo-limits
  namespace: demo
spec:
  limits:
    - type: Container
      default:
        cpu: 200m
        memory: 128Mi
      defaultRequest:
        cpu: 100m
        memory: 64Mi
```

```bash
kubectl create namespace quota-demo
```

```bash
sed 's/namespace: demo/namespace: quota-demo/' quota-and-limitrange.yaml | kubectl apply -f -
```

```bash
for p in p1 p2 p3; do kubectl run $p --image=nginx:1.27 -n quota-demo; done
```

```text
pod/p1 created
pod/p2 created
Error from server (Forbidden): pods "p3" is forbidden: exceeded quota: demo-quota, requested: pods=1, used: pods=2, limited: pods=2
```

```bash
kubectl describe resourcequota demo-quota -n quota-demo
```

```text
Resource         Used   Hard
--------         ----   ----
pods             2      2
requests.cpu     200m   1
requests.memory  128Mi  1Gi
```

`p1`、`p2` 都没有写资源，`requests.cpu` 却记了 200m：LimitRange 给每个容器补了 100m 的默认 request。

```bash
kubectl delete namespace quota-demo
```

`LimitRange` 负责给未写 requests/limits 的容器补默认值，`ResourceQuota` 负责限制命名空间总量。两者经常一起使用：没有 LimitRange 时，未设置 requests 的 Pod 可能绕过配额计算。

### 面板的认证与最小权限

集群面板（Headlamp、Kuboard 等）不是“装了就能用”的匿名入口，用户在面板里的每个操作都以登录身份调用 API Server。推荐给面板一个只读身份：

```bash
kubectl create namespace headlamp
kubectl create serviceaccount viewer -n headlamp
kubectl create clusterrolebinding headlamp-viewer \
  --clusterrole=view \
  --serviceaccount=headlamp:viewer
TOKEN=$(kubectl create token viewer -n headlamp --duration=8h)
```

把 Token 粘贴到面板登录页。只给 `view` 权限，避免使用 `cluster-admin` 的长期 Token。Kubernetes Dashboard 已退役，部署 Headlamp 与 Kuboard 的完整步骤见 [集群面板](../delivery/dashboards)。

::: warning 准入控制器不是“可选插件”
Pod Security、ResourceQuota、LimitRange 都是内置准入能力；关闭它们会让命名空间隔离形同虚设。外部 Webhook 故障时，要评估 `failurePolicy: Fail` 是否会导致整个集群无法创建 Pod。
:::

对应原书第 9 章的 `limitrange-*.yaml`、`resourcequota-demo.yaml`、`dashboard.yaml` 与 RBAC 示例。

## CSR API：手工签发证书

仓库中的 `examples/authn_and_authz/certificate-sign-request-demo` 演示了这条链路。核心步骤：

```bash
openssl genrsa -out mason.key 2048
openssl req -new -key mason.key -out mason.csr -subj "/CN=mason/O=dev"
```

```yaml [mason-csr.yaml]
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: mason
spec:
  request: <base64 编码的 CSR>
  signerName: kubernetes.io/kube-apiserver-client
  usages:
    - client auth
```

```bash
# 生成 base64 并替换
CSR=$(cat mason.csr | base64 | tr -d '\n')
sed "s|<base64 编码的 CSR>|${CSR}|" mason-csr.yaml | kubectl apply -f -

kubectl get csr mason
kubectl certificate approve mason
kubectl get csr mason -o jsonpath='{.status.certificate}' | base64 -d > mason.crt
```

配置 kubeconfig：

```bash
kubectl config set-credentials mason \
  --client-certificate=mason.crt \
  --client-key=mason.key

kubectl config set-context mason \
  --cluster=kubernetes \
  --user=mason

kubectl --context=mason auth whoami
```

新用户默认没有任何权限，需要额外绑定 Role。这正是「认证」与「授权」分离的体现。

::: tip 证书里有什么

`CN` 是用户名，`O` 是组。RBAC 的 subject 可以用 `User` 或 `Group` 匹配。不要把 `O=system:masters` 签给普通用户，那是超级权限组。
:::

## Secret 与静态加密

Secret 默认以 base64 存在 etcd。生产环境至少做三件事：

1. 开启 etcd 静态加密（`EncryptionConfiguration`）；
2. 限制 Secret 的 RBAC，禁止普通用户 `list`；
3. 使用 External Secrets / Sealed Secrets 管理密钥来源。

检查是否有权限：

```bash
kubectl auth can-i list secrets -n demo
kubectl auth can-i get secrets -n demo
```

## 网络与供应链

- **NetworkPolicy**：默认拒绝 + 按需放行，参见 [服务与网络](network)。
- **镜像**：使用不可变 tag / digest，启用镜像签名与漏洞扫描。
- **准入**：用 Kyverno / OPA Gatekeeper 强制「禁止 latest」「必须设置 resources」等策略。
- **运行时**：启用 seccomp、AppArmor，限制 hostPath 与 hostNetwork。

## 动手实验

**环境**：任意集群，当前 kubectl 为集群管理员；清单和脚本位于 [`labs/core/security/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/security)。

```bash
cd k8s-handbook/labs/core/security
```

```bash
kubectl create namespace demo && kubectl run web -n demo --image=nginx:1.27
```

### 实验一：给应用一个只读的 ServiceAccount

**步骤 1 · 创建 ServiceAccount、Role、RoleBinding**

```bash
kubectl apply -f serviceaccount.yaml -f rbac.yaml
```

```text
serviceaccount/reader created
role.rbac.authorization.k8s.io/pod-reader created
rolebinding.rbac.authorization.k8s.io/pod-reader-binding created
```

**步骤 2 · 用 `auth can-i` 预演权限**

管理员可以「扮演」任何身份来检查权限，不需要拿到它的凭据：

```bash
SA=system:serviceaccount:demo:reader
```

```bash
for check in "get pods" "list pods" "get pods/log" "delete pods" "get secrets" "get pods -n default"; do printf '%-22s %s\n' "$check" "$(kubectl auth can-i $check -n demo --as=$SA 2>/dev/null)"; done
```

```text
get pods               yes
list pods              yes
get pods/log           yes
delete pods            no
get secrets            no
get pods -n default    no
```

最后一行：`-n default` 覆盖了 `-n demo`，Role 是命名空间级的，在别的命名空间里没有任何权限。列出这个身份的全部权限：

```bash
kubectl auth can-i --list -n demo --as=$SA | head -5
```

```text
Resources                                       Non-Resource URLs   Resource Names   Verbs
selfsubjectreviews.authentication.k8s.io        []                  []               [create]
selfsubjectaccessreviews.authorization.k8s.io   []                  []               [create]
pods/log                                        []                  []               [get list watch]
pods                                            []                  []               [get list watch]
```

**步骤 3 · 用它的 Token 真正发起请求**

```bash
TOKEN=$(kubectl create token reader -n demo --duration=1h)
```

Token 是短期的 JWT，解码可以看到身份和过期时间：

```bash
echo "$TOKEN" | cut -d. -f2 | base64 -d 2>/dev/null | jq '{sub, exp, aud}'
```

```json
{
  "sub": "system:serviceaccount:demo:reader",
  "exp": 1764590400,
  "aud": ["https://kubernetes.default.svc.cluster.local"]
}
```

用这个 Token 访问 API（`--kubeconfig=/dev/null` 确保不会混用管理员凭据）：

```bash
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
```

```bash
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ca.crt
```

```bash
kubectl --kubeconfig=/dev/null --server="$SERVER" --certificate-authority=ca.crt --token="$TOKEN" get pods -n demo
```

```text
NAME   READY   STATUS    RESTARTS   AGE
web    1/1     Running   0          3m
```

```bash
kubectl --kubeconfig=/dev/null --server="$SERVER" --certificate-authority=ca.crt --token="$TOKEN" delete pod web -n demo
```

```text
Error from server (Forbidden): pods "web" is forbidden: User "system:serviceaccount:demo:reader" cannot delete resource "pods" in API group "" in the namespace "demo"
```

错误信息完整说明了「谁、对什么、做什么」被拒绝，这正是排查 RBAC 问题时要读的那一行。

### 实验二：给一个「人」签发证书并授权

**目标**：用 CSR API 为用户 `mason`（组 `dev`）签发客户端证书，生成独立的 kubeconfig，通过**组**授权。

**步骤 1 · 签发证书**

`create-user.sh` 依次完成：生成私钥 → 生成 CSR（CN=用户名，O=组）→ 提交 CertificateSigningRequest → 批准 → 取回证书 → 生成 kubeconfig。

```bash
./create-user.sh mason dev
```

```text
certificatesigningrequest.certificates.k8s.io/mason created
certificatesigningrequest.certificates.k8s.io/mason approved
subject=CN=mason, O=dev
notAfter=Dec  2 10:00:00 2026 GMT
已生成 mason.kubeconfig
```

Kubernetes 没有「用户」对象：用户名和组都来自证书的 CN 和 O 字段，API Server 只校验证书是否由集群 CA 签发。

**步骤 2 · 没授权之前**

```bash
kubectl --kubeconfig=mason.kubeconfig get pods -n demo
```

```text
Error from server (Forbidden): pods is forbidden: User "mason" cannot list resource "pods" in API group "" in the namespace "demo"
```

认证通过了（API Server 认出了 `mason`），授权没有通过。

**步骤 3 · 授权给 dev 组**

```yaml [rbac-group.yaml]
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: dev-pod-reader
  namespace: demo
subjects:
  - kind: Group
    name: dev
    apiGroup: rbac.authorization.k8s.io
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: pod-reader
```

```bash
kubectl apply -f rbac-group.yaml
```

```bash
kubectl --kubeconfig=mason.kubeconfig get pods -n demo
```

```text
NAME   READY   STATUS    RESTARTS   AGE
web    1/1     Running   0          8m
```

```bash
kubectl --kubeconfig=mason.kubeconfig auth whoami
```

```text
ATTRIBUTE                                           VALUE
Username                                            mason
Groups                                              [dev system:authenticated]
Extra: authentication.kubernetes.io/credential-id   [X509SHA256=...]
```

按组授权的好处：新同事签发 `O=dev` 的证书即可获得同样权限，不用逐个改 RoleBinding。

::: warning 证书无法吊销
Kubernetes 不支持吊销客户端证书。证书泄露后只能等它过期（脚本里设置了 1 天），或者删除对应的 RoleBinding。生产中给人用的身份应接入 OIDC（如 Keycloak、Dex），证书只留给组件和紧急管理员。
:::

### 实验三：Pod Security Admission

**目标**：给命名空间启用 `restricted` 级别，看不合规的 Pod 被拒绝，再用合规的 Pod 通过。

先用 `dry-run` 评估现有 Pod 会不会违规：

```bash
kubectl label --dry-run=server --overwrite ns demo pod-security.kubernetes.io/enforce=restricted
```

```text
Warning: existing pods in namespace "demo" violate the new PodSecurity enforce level "restricted:latest"
Warning: web: allowPrivilegeEscalation != false, unrestricted capabilities, runAsNonRoot != true, seccompProfile
namespace/demo labeled (server dry run)
```

确认后真正启用：

```bash
kubectl label --overwrite ns demo pod-security.kubernetes.io/enforce=restricted
```

已运行的 Pod 不受影响，新 Pod 才会被检查：

```bash
kubectl run bad -n demo --image=nginx:1.27
```

```text
Error from server (Forbidden): pods "bad" is forbidden: violates PodSecurity "restricted:latest": allowPrivilegeEscalation != false (container "bad" must set securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (container "bad" must set securityContext.capabilities.drop=["ALL"]), runAsNonRoot != true (pod or container "bad" must set securityContext.runAsNonRoot=true), seccompProfile (pod or container "bad" must set securityContext.seccompProfile.type to "RuntimeDefault" or "Localhost")
```

错误信息逐条列出了缺少的设置。`secure-pod.yaml` 把它们全部补齐：

```bash
kubectl apply -n demo -f secure-pod.yaml && kubectl -n demo wait --for=condition=Ready pod/secure-demo
```

```bash
kubectl -n demo exec secure-demo -- sh -c 'id; touch /etc/test 2>&1; wget -qO- localhost:8080 | head -4'
```

```text
uid=1000 gid=3000 groups=2000
touch: /etc/test: Read-only file system
<!DOCTYPE html>
<html>
<head>
<title>Welcome to nginx!</title>
```

进程以非 root 运行，根文件系统只读，服务正常。官方 `nginx` 镜像要以 root 绑定 80 端口，所以这里换成了监听 8080 的 `nginx-unprivileged`——满足 restricted 往往需要镜像本身支持非 root 运行。

### 清理

```bash
kubectl delete namespace demo
```

```bash
kubectl delete csr mason --ignore-not-found && rm -f mason.* ca.crt
```

## 排错表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Forbidden` | RBAC 未授权 | `kubectl auth can-i --list`、检查 Binding |
| `Unauthorized` | 证书/Token 无效 | `kubectl config view`、检查过期时间 |
| SA 无法访问 API | 未绑定 Role / Token 未挂载 | `describe pod`、`automountServiceAccountToken` |
| Pod 被 PSA 拒绝 | 违反 restricted | 看错误信息，补 securityContext |
| Secret 读不到 | RBAC 限制 / 命名空间错 | `auth can-i get secrets` |
| 证书过期 | 客户端证书未轮换 | 重新签发，检查 `kubeadm certs` |
| `exec` 被拒绝 | RBAC 缺少 `pods/exec` | 单独授权 `pods/exec` |

## 进阶挑战

1. 创建一个只能 `get` 单个 Pod（`resourceNames`）的 Role，验证 `list` 被拒绝。
2. 用 `kubectl auth reconcile` 更新 RoleBinding，观察它如何合并权限。
3. 给命名空间启用 `baseline`，找出一个不合规的 Pod 并修复。
4. 用 CSR API 签发一个属于 `dev` 组的证书，绑定一个只读 Role。
5. 检查集群中所有 `cluster-admin` 绑定，判断哪些可以降级。

## 小结

- 安全是分层防御：认证 → 授权 → 准入 → 审计。
- RBAC 要最小权限，避免给应用 `cluster-admin`。
- SecurityContext + PSA 是 Pod 层的基线，Secret 要配合加密与外部密钥管理。
- 认证与授权分离：证书只证明身份，权限来自 Binding。
- 准入控制是策略落地的最后一道闸门，Dashboard 也必须使用最小权限 Token。

## 延伸阅读

- [RBAC 授权](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Pod 安全标准](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [证书签发](https://kubernetes.io/docs/reference/access-authn-authz/certificate-signing-requests/)
- 原仓库示例：[examples/authn_and_authz](https://github.com/iKubernetes/learning-k8s/tree/master/examples/authn_and_authz)
- 下一章：[平台能力总览](../platform/index)
