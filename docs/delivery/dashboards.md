---
level: "L4 · 实战"
difficulty: "进阶"
duration: "55 分钟"
prereq: "Service 与 Ingress、RBAC、存储与持久化"
---

# 集群面板：Headlamp 与 Kuboard

> 命令行是排错的主战场，但团队里总有人需要「看见」集群：开发想看自己的命名空间，运维想快速定位一次发布。本章部署两个面板，并借它们讲清一件容易被忽略的事：面板的权限，就是集群的权限。

## 你将学到

- Headlamp 与 Kuboard 的定位差异，以及 Kubernetes Dashboard 退役后该选什么
- 面板自身的 ServiceAccount 与「登录用的身份」是两回事
- 用 `view`、`edit` 内置 ClusterRole 给出只读与 namespace 级读写两种身份
- 短期 Token（`kubectl create token`）与长期 Token Secret 的区别
- 用 `kubectl auth can-i` 验证权限，而不是靠点按钮试

## 为什么需要它

`kubectl` 的表达力最强，但它不适合回答「这个 namespace 里到底有哪些对象、谁在重启、资源用到哪」。图形面板补的是**横向浏览**能力：一眼看到工作负载、Pod、事件、日志、YAML 之间的关系。

| 维度 | Headlamp | Kuboard v3 | Kubernetes Dashboard |
| --- | --- | --- | --- |
| 维护方 | Kubernetes SIG UI | 国内社区（eipwork） | **已退役**，仓库归档 |
| 登录方式 | Token / OIDC，权限跟随登录身份 | 自有账号体系 + 导入集群时的身份 | Token |
| 多集群 | 支持（多个 kubeconfig context） | 支持（kubeconfig 或 Agent） | 不支持 |
| 扩展 | 插件机制 | 内置大量运维功能 | 无 |
| 安装 | Helm chart | 单容器 | — |

Kubernetes Dashboard 在 2026 年初移入 `kubernetes-retired` 组织并归档，官方推荐的替代是 Headlamp。旧教程里的 `recommended.yaml` 还能下载，但不会再有安全更新，新集群不要再装。

面板一旦暴露在 Ingress 上，就等于把 API Server 的一部分能力搬进了浏览器。默认口令加 `cluster-admin`，是很多集群被横向移动的起点。

## 核心概念

### 面板的身份与登录的身份

面板 Pod 自己有一个 ServiceAccount，登录的人还有一个身份，两者经常被混为一谈：

| 面板 | Pod 的 SA 用来做什么 | 用户操作走谁的权限 |
| --- | --- | --- |
| Headlamp | 基本不用（in-cluster 模式下读取集群信息） | **登录时粘贴的 Token 对应的身份** |
| Kuboard | 访问它自己的数据 | 导入集群时提供的 kubeconfig / Token 身份，再叠加 Kuboard 内部的用户授权 |

Headlamp chart 默认 `clusterRoleBinding.create: true`，给它自己的 SA 绑 `cluster-admin`。本章把它关掉：Headlamp 不需要这个权限，留着只会扩大 Pod 被攻破后的影响面。

Kuboard 的风险在另一处：它有自己的账号体系（默认 `admin/Kuboard123`），导入集群时如果给了 `cluster-admin` 的 kubeconfig，那么任何能登录 Kuboard 的人都等于集群管理员。

```mermaid
%% title: 集群面板：身份决定权限
flowchart LR
  subgraph L_user["浏览器"]
    b("<b>用户</b>"):::external
    ing("<b>Traefik<br/>Ingress</b><br/>*.home.arpa"):::frontend
  end
  subgraph L_panel["面板"]
    hl("<b>Headlamp</b><br/>登录 Token 的身份"):::frontend
    kb("<b>Kuboard</b><br/>导入集群的身份"):::backend
  end
  subgraph L_k8s["Kubernetes"]
    api("<b>kube-apiserver</b><br/>RBAC"):::security
    v[("<b>ClusterRole<br/>view</b><br/>只读")]:::database
    e[("<b>RoleBinding<br/>edit</b><br/>仅 dev")]:::database
  end
  b --> ing
  ing --> hl
  ing --> kb
  hl -- "Bearer Token" --> api
  kb -- "长期 Token" --> api
  api -- "鉴权" --> v
  api -- "鉴权" --> e
```

> 图：浏览器经 Traefik 进入面板，面板再带着某个身份访问 API Server；真正决定能做什么的是那个身份上的 RBAC。

### 内置的四个面向用户的 ClusterRole

| ClusterRole | 能做什么 | 典型用途 |
| --- | --- | --- |
| `view` | 读大部分对象，**不能读 Secret** | 只读面板、审计 |
| `edit` | 读写大部分对象（含 Secret），不能改 RBAC | 开发者在自己的 namespace |
| `admin` | `edit` + 管理 namespace 内的 Role/RoleBinding | namespace 负责人 |
| `cluster-admin` | 一切 | 集群管理员，不要给面板 |

同一个 ClusterRole 用 ClusterRoleBinding 绑定是全集群生效，用 RoleBinding 绑定则只在那个 namespace 生效。`developer` 身份就是「RoleBinding 引用 ClusterRole `edit`」，这是最省事的 namespace 授权方式。

### 两种 Token

- **短期 Token**：`kubectl create token <sa> --duration=8h`，由 TokenRequest API 签发，到期失效，不落地存储。登录面板首选。
- **长期 Token**：创建 `type: kubernetes.io/service-account-token` 的 Secret，控制器往里填一个永不过期的 Token。v1.24 起不再自动创建，需要显式声明。只在被导入的系统要求固定 Token 时使用（比如 Kuboard 导入集群），并且要能随时删 Secret 吊销。

## 动手实验

### 实验：部署 Headlamp 与 Kuboard，用三种身份登录并验证权限

**目标**：两个面板都能通过 `*.home.arpa` 访问；只读身份看得到但改不了，开发者身份只看得到 `dev`；Kuboard 以只读身份导入集群。

**环境**：统一实验环境，Traefik（入口 192.168.2.210）与默认 StorageClass。清单在 [`labs/delivery/dashboards/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/dashboards)。

**步骤 1 · 安装 Headlamp**

```yaml [labs/delivery/dashboards/headlamp-values.yaml]
clusterRoleBinding:
  create: false

ingress:
  enabled: true
  ingressClassName: traefik
  hosts:
    - host: headlamp.home.arpa
      paths:
        - path: /
          type: Prefix
```

```bash
cd labs/delivery/dashboards
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo update
helm install headlamp headlamp/headlamp --version 0.46.0 \
  -n headlamp --create-namespace -f headlamp-values.yaml
kubectl -n headlamp rollout status deploy/headlamp
kubectl -n headlamp get pod,svc,ingress
```

```console
NAME                            READY   STATUS    RESTARTS   AGE
pod/headlamp-6f9d8c7b5d-x2k9p   1/1     Running   0          40s

NAME               TYPE        CLUSTER-IP     PORT(S)
service/headlamp   ClusterIP   10.96.77.140   80/TCP

NAME                                 CLASS     HOSTS                ADDRESS
ingress.networking.k8s.io/headlamp   traefik   headlamp.home.arpa   192.168.2.210
```

确认 chart 没有绑 cluster-admin：

```bash
kubectl get clusterrolebinding -o wide | grep -i headlamp || echo "no clusterrolebinding for headlamp"
```

**步骤 2 · 创建两个登录身份**

```yaml [labs/delivery/dashboards/rbac-readonly.yaml]
apiVersion: v1
kind: ServiceAccount
metadata:
  name: viewer
  namespace: headlamp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-viewer
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: view
subjects:
  - kind: ServiceAccount
    name: viewer
    namespace: headlamp
```

```yaml [labs/delivery/dashboards/rbac-dev-namespace.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: dev
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: developer
  namespace: headlamp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: developer-edit
  namespace: dev
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: edit
subjects:
  - kind: ServiceAccount
    name: developer
    namespace: headlamp
```

```bash
kubectl apply -f rbac-readonly.yaml -f rbac-dev-namespace.yaml
kubectl -n dev create deployment web --image=nginx:1.29 --replicas=2
```

**步骤 3 · 先用命令验证权限**

```bash
V=system:serviceaccount:headlamp:viewer
D=system:serviceaccount:headlamp:developer

kubectl auth can-i list pods -A --as=$V
kubectl auth can-i delete pods -n dev --as=$V
kubectl auth can-i get secrets -n kube-system --as=$V

kubectl auth can-i delete pods -n dev --as=$D
kubectl auth can-i list pods -n kube-system --as=$D
```

```console
yes
no
no
yes
no
```

`kubectl auth can-i --list --as=$D -n dev` 会列出 developer 在 `dev` 里的全部权限。这一步比在界面上点来点去可靠得多。

**步骤 4 · 用只读身份登录 Headlamp**

```bash
echo "192.168.2.210 headlamp.home.arpa kuboard.home.arpa" | sudo tee -a /etc/hosts
kubectl -n headlamp create token viewer --duration=8h
```

浏览器打开 `http://headlamp.home.arpa`，把 Token 粘贴到登录框。验证：

1. Cluster → Namespaces 能看到所有 namespace；Workloads 能看到 `dev/web`。
2. 打开 `web` 的 Pod，删除、编辑按钮点下去会报 `forbidden`。
3. Config → Secrets 列表为空或报无权限——`view` 不含 Secret。

**步骤 5 · 换开发者身份登录**

右上角退出，用 developer 的 Token 重新登录：

```bash
kubectl -n headlamp create token developer --duration=8h
```

Namespaces 列表会报无权限（developer 没有 list namespaces 的集群级权限）。在左上角的 namespace 选择器里手动输入 `dev`，就能看到 `web` 并可以伸缩、删除 Pod、编辑 YAML。切到 `default` 则什么都看不到。

**步骤 6 · 部署 Kuboard**

```yaml [labs/delivery/dashboards/kuboard/kuboard.yaml（节选）]
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: kuboard
  namespace: kuboard
spec:
  serviceName: kuboard
  replicas: 1
  selector:
    matchLabels:
      app: kuboard
  template:
    metadata:
      labels:
        app: kuboard
    spec:
      containers:
        - name: kuboard
          image: eipwork/kuboard:v3.5.2.10
          env:
            - name: KUBOARD_ENDPOINT
              value: http://kuboard.home.arpa
            - name: KUBOARD_AGENT_SERVER_TCP_PORT
              value: "10081"
            - name: KUBOARD_AGENT_SERVER_UDP_PORT
              value: "10081"
          ports:
            - name: http
              containerPort: 80
          volumeMounts:
            - name: data
              mountPath: /data
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 5Gi
```

Kuboard v3 单容器内置 etcd，用户、集群、审计数据都在 `/data`，所以用 StatefulSet + PVC。`KUBOARD_ENDPOINT` 必须和浏览器里的地址一致，否则登录后跳转和 Agent 注册都会出错。

```bash
kubectl apply -f kuboard/kuboard.yaml
kubectl -n kuboard rollout status statefulset/kuboard
kubectl -n kuboard get pod,pvc,ingress
curl -s -o /dev/null -w '%{http_code}\n' http://kuboard.home.arpa/
```

```console
200
```

打开 `http://kuboard.home.arpa`，用 `admin` / `Kuboard123` 登录，**第一件事是改密码**（右上角用户 → 修改密码）。

**步骤 7 · 以只读身份导入集群**

Kuboard 导入集群时需要一个固定的身份。给它只读的长期 Token：

```yaml [labs/delivery/dashboards/kuboard/kuboard-viewer.yaml（节选）]
apiVersion: v1
kind: Secret
metadata:
  name: kuboard-viewer-token
  namespace: kuboard
  annotations:
    kubernetes.io/service-account.name: kuboard-viewer
type: kubernetes.io/service-account-token
```

```bash
kubectl apply -f kuboard/kuboard-viewer.yaml
kubectl -n kuboard get secret kuboard-viewer-token -o jsonpath='{.data.token}' | base64 -d; echo
kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.server}'; echo
kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > /tmp/ca.crt
```

在 Kuboard 首页「添加集群」→ 选 Token 方式，填 API Server 地址（`https://k8s-api.home.arpa:6443`）、CA 证书内容和上面的 Token。导入后能浏览所有 namespace，但在任何工作负载上点删除都会被 API Server 拒绝。

吊销这个身份只需删 Secret：

```bash
kubectl -n kuboard delete secret kuboard-viewer-token
```

Kuboard 里该集群随即变为无法访问。实验完成后可以重新 apply 恢复。

**步骤 8 · 故障演练：面板的 SA 权限过大**

模拟 chart 默认行为，给 Headlamp 的 SA 绑上 cluster-admin，再从 Pod 内部看它能做什么：

```bash
kubectl create clusterrolebinding headlamp-danger --clusterrole=cluster-admin --serviceaccount=headlamp:headlamp
kubectl auth can-i '*' '*' --as=system:serviceaccount:headlamp:headlamp
kubectl delete clusterrolebinding headlamp-danger
kubectl auth can-i '*' '*' --as=system:serviceaccount:headlamp:headlamp
```

```console
yes
no
```

只要面板 Pod 有漏洞被利用，攻击者拿到的就是这个 SA 的 Token。所以面板自身的 SA 越小越好。

**步骤 9 · 清理**

```bash
helm -n headlamp uninstall headlamp
kubectl delete -f rbac-readonly.yaml -f rbac-dev-namespace.yaml
kubectl delete -f kuboard/
kubectl -n kuboard delete pvc --all
kubectl delete namespace headlamp kuboard
```

### 验证清单

- [ ] `headlamp.home.arpa`、`kuboard.home.arpa` 都返回 200
- [ ] Headlamp 的 SA 没有任何 ClusterRoleBinding
- [ ] viewer 登录后能看所有 namespace，删除操作报 forbidden，看不到 Secret
- [ ] developer 登录后只能在 `dev` 里操作
- [ ] Kuboard 默认密码已修改，集群以只读 Token 导入，删 Secret 后访问失效

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Headlamp 登录后一片空白 | Token 对应身份没有 list namespaces 权限 | 正常现象（如 developer），手动选择 namespace |
| Headlamp 登录报 `Unauthorized` | Token 过期或复制不完整 | 重新 `kubectl create token`，注意不要带换行 |
| Kuboard 页面跳到 `localhost` 或旧域名 | `KUBOARD_ENDPOINT` 与访问地址不一致 | 改 env 后 `rollout restart` |
| Kuboard 导入集群报证书错误 | CA 填错，或 API 地址不在证书 SAN 里 | 用 kubeconfig 里的 CA 与 server 地址 |
| Kuboard 重启后要重新初始化 | `/data` 没挂 PVC | 检查 `volumeClaimTemplates` 与 PVC 状态 |
| `kubectl get secret <sa>-token-xxxx` 找不到 | v1.24 起不再自动生成 SA Token Secret | 用 `kubectl create token`，或显式创建 Token Secret |

## 进阶挑战

1. 给 Headlamp 接 OIDC（Keycloak 或 Dex），让用户用公司账号登录，RBAC 绑定到 OIDC 组而不是 ServiceAccount。
2. 写一个自定义 ClusterRole：在 `view` 基础上允许 `pods/log` 与 `pods/exec`，给值班同学使用，并用 `kubectl auth can-i create pods/exec` 验证。
3. 给 Kuboard 的 Ingress 加 Traefik BasicAuth 中间件，形成「网关认证 + 应用认证」两层防护。

## 小结

- Kubernetes Dashboard 已退役，新集群用 Headlamp；Kuboard 适合需要大量运维功能的团队。
- 面板的权限就是集群的权限：面板 Pod 的 SA 尽量不给权限，用户操作走登录身份的 RBAC。
- `view` 做只读、RoleBinding + `edit` 做 namespace 授权，覆盖绝大多数场景。
- 登录用短期 Token，导入系统才用长期 Token Secret，并且随时能删。

## 延伸阅读

- [Headlamp](https://headlamp.dev/docs/latest/)
- [Kuboard v3 在 Kubernetes 中安装](https://kuboard.cn/install/v3/install-in-k8s.html)
- [面向用户的 ClusterRole](https://kubernetes.io/docs/reference/access-authn-authz/rbac/#user-facing-roles)
- 相关章节：[GitLab 平台部署](gitlab)、[私有云环境综合案例](private-cloud)
