---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Helm、Kustomize、GitOps 原理"
---

# Argo CD：用 Git 管理集群

::: info 本文清单
所有 YAML 与脚本位于 [`labs/gitops/argocd/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/gitops/argocd)，文末「本文清单文件」一节有完整内容。
:::

把本仓库作为“唯一事实来源”：清单推送到 `main`，Argo CD 自动同步到集群，手工改动会被自愈回滚。

| 文件 | 说明 |
| --- | --- |
| `values.yaml` | Helm values：域名、关闭内置 TLS、禁用 Dex |
| `ingressroute.yaml` | Traefik 暴露 `argocd.home.arpa`（UI + gRPC） |
| `applications/root.yaml` | App of Apps 根应用，管理 `applications/` 目录 |
| `applications/podinfo.yaml` | 从本仓库部署 podinfo 示例 |
| `applications/kyverno-policies.yaml` | 用 GitOps 管理 Kyverno 策略 |

先看 App of Apps 结构：

```mermaid
%% title: App of Apps：根应用管理子应用
flowchart TD
  user["浏览器 / argocd CLI"]:::external
  ing["Traefik IngressRoute<br/>UI + gRPC"]:::messagebus
  srv["argocd-server<br/>UI · REST · gRPC"]:::frontend
  git[("k8s-handbook<br/>Git 仓库")]:::database
  root["Application root<br/>App of Apps"]:::backend
  podinfo["Application<br/>podinfo"]:::backend
  kyverno["Application<br/>kyverno-policies"]:::backend
  cluster["集群工作负载"]:::cloud

  user -->|"访问"| ing
  ing -->|"转发"| srv
  srv -->|"拉取清单"| git
  srv -->|"创建"| root
  root -->|"监听目录"| git
  root -->|"生成"| podinfo
  root -->|"生成"| kyverno
  podinfo -->|"同步"| cluster
  kyverno -->|"同步"| cluster
```

## 安装

```bash
helm repo add argo https://argoproj.github.io/argo-helm && helm repo update
```

```bash
helm upgrade --install argocd argo/argo-cd --version 10.20.11 -n argocd --create-namespace -f values.yaml
```

```bash
kubectl apply -f ingressroute.yaml
```

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

浏览器打开 `http://argocd.home.arpa`，用户名 `admin`，密码为上一步输出。登录后请修改密码并删除 `argocd-initial-admin-secret`。

## 接入本仓库（App of Apps）

```bash
kubectl apply -f applications/root.yaml
```

```bash
kubectl -n argocd get applications
```

之后只需往 `applications/` 目录提交新的 `Application` 清单并推送，Argo CD 会自动创建它。

## 命令行

```bash
brew install argocd
```

```bash
argocd login argocd.home.arpa --grpc-web --plaintext --username admin
```

```bash
argocd app list
```

```bash
argocd app sync podinfo
```

## 排障

| 现象 | 处理 |
| --- | --- |
| UI 无限重定向 | 确认 `configs.params.server.insecure: true` 已生效：`kubectl -n argocd rollout restart deploy argocd-server` |
| 应用一直 `OutOfSync` | `argocd app diff <app>` 查看差异；CRD 默认字段导致的差异可用 `ignoreDifferences` 忽略 |
| 拉不到 GitHub | repo-server 需要能访问外网；私有仓库需 `argocd repo add` 配置凭据 |

官方文档：https://argo-cd.readthedocs.io

## 本文清单文件

以下文件位于仓库的 [`labs/gitops/argocd/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/gitops/argocd)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/gitops/argocd
```

::: details applications/kyverno-policies.yaml

````yaml [applications/kyverno-policies.yaml]
# 用 GitOps 管理 Kyverno 策略：改 security/kyverno/policies/ 下的 YAML 并推送即可生效。
# 前置：Kyverno 已安装（见 security/kyverno）。
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kyverno-policies
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/Jas0n0ss/k8s-handbook.git
    targetRevision: main
    path: labs/security/kyverno/policies
  destination:
    server: https://kubernetes.default.svc
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
````

:::

::: details applications/podinfo.yaml

````yaml [applications/podinfo.yaml]
# 部署上游 podinfo 示例（kustomize）
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: podinfo
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/stefanprodan/podinfo.git
    targetRevision: HEAD
    path: kustomize
  destination:
    server: https://kubernetes.default.svc
    namespace: podinfo
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
````

:::

::: details applications/root.yaml

````yaml [applications/root.yaml]
# App of Apps：Argo CD 监听 gitops/argocd/applications/ 目录，
# 目录里新增的每个 Application 都会被自动创建。
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/Jas0n0ss/k8s-handbook.git
    targetRevision: main
    path: labs/gitops/argocd/applications
    directory:
      exclude: root.yaml   # 不要管理自己
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
````

:::

::: details ingressroute.yaml

````yaml [ingressroute.yaml]
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: argocd-server
  namespace: argocd
spec:
  entryPoints:
    - web
  routes:
    # UI + REST API
    - match: Host(`argocd.home.arpa`)
      kind: Rule
      priority: 10
      services:
        - name: argocd-server
          port: 80
    # gRPC（argocd CLI 不加 --grpc-web 时使用）
    - match: Host(`argocd.home.arpa`) && Header(`Content-Type`, `application/grpc`)
      kind: Rule
      priority: 11
      services:
        - name: argocd-server
          port: 80
          scheme: h2c
````

:::

::: details values.yaml

````yaml [values.yaml]
# Argo CD Helm values（chart: argo/argo-cd 10.x，Argo CD v3.6）
# 安装：helm upgrade --install argocd argo/argo-cd --version 10.20.11 -n argocd --create-namespace -f values.yaml

global:
  # UI 与 CLI 使用的外部域名
  domain: argocd.home.arpa

configs:
  params:
    # TLS 在 Traefik 终结或走纯 HTTP，argocd-server 本身不再做 HTTPS 重定向
    server.insecure: true
  cm:
    # 每 3 分钟轮询一次 Git（默认值），可接 Webhook 实现秒级同步
    timeout.reconciliation: 180s

# 家用集群不需要 SSO
dex:
  enabled: false

# 单副本即可；生产环境请开启 HA（redis-ha + 多副本 server/repoServer）
server:
  replicas: 1
  ingress:
    enabled: false   # 用下方 IngressRoute 暴露

repoServer:
  replicas: 1

applicationSet:
  replicas: 1

notifications:
  enabled: false
````

:::
