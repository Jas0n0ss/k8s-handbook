---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Argo CD 基础、Helm values、Git"
---

# 用 GitOps 管住 20 个应用

> 装到第 10 个应用时，你会开始忘记每个 release 用了哪份 values、改过哪个参数、为什么当时要加那个 annotation。GitOps 解决的不是「自动部署」，而是「让集群状态可解释、可回滚、可重建」。

```mermaid
%% title: Homelab 的 GitOps 结构
flowchart TB
  repo[("Git 仓库<br/>apps/ + values/")]:::database
  root("Root Application<br/>app-of-apps"):::cloud
  app1("Application<br/>ollama"):::frontend
  app2("Application<br/>immich"):::frontend
  app3("Application<br/>vaultwarden"):::frontend
  argo("Argo CD<br/>对比 + 同步"):::backend
  cluster("Kubernetes<br/>实际状态"):::security

  repo -->|"读取"| root
  root --> app1
  root --> app2
  root --> app3
  app1 --> argo
  app2 --> argo
  app3 --> argo
  argo -->|"apply / prune"| cluster
  cluster -->|"状态回写"| argo
```

> 图：Git 是唯一事实源，Root Application 管一组子 Application，Argo CD 负责把差异收敛掉。

## 你将学到

- 把 20 个 Helm release 的 values 收进一个 Git 仓库，按应用拆分 Application
- 用 app-of-apps + sync-wave 处理「命名空间 → 数据库 → 应用」的顺序
- 用多源 Application 同时引用 Helm 仓库和 values 仓库
- 用 Sealed Secrets / External Secrets 避免把密码提交进 Git
- 设计一套「换机器也能重建」的恢复流程

## 仓库结构

不要把 20 个 values 塞进一个文件。按「应用」拆 Application，按「环境」拆目录，后续加新应用只需要加一个文件：

```text
homelab-gitops/
├── root-app.yaml              # app-of-apps 根应用
├── apps/
│   ├── 00-namespaces.yaml     # 所有命名空间，sync-wave -1
│   ├── 10-ollama.yaml
│   ├── 10-open-webui.yaml
│   ├── 20-immich.yaml
│   ├── 20-immich-db.yaml
│   ├── 30-vaultwarden.yaml
│   └── ...
└── values/                    # 从 k8s-handbook/labs/homelab 复制或子模块
    ├── ai/ollama-values.yaml
    ├── media/immich-values.yaml
    └── ...
```

| 目录 | 放什么 | 不要放什么 |
| --- | --- | --- |
| `apps/` | Application、Namespace、少量 CR | 大段 values、密码 |
| `values/` | Helm values、Ingress、PVC 清单 | 私钥、Token、真实密码 |
| `secrets/` | SealedSecret 或 ExternalSecret | 明文 Secret |

values 可以直接用本仓库 `labs/homelab/` 下的文件，也可以复制到自己的仓库；用子模块或 CI 同步时注意版本锁定，避免上游改动直接影响生产集群。

## 实验：从单个应用开始

**目标**：用 Argo CD 接管一个 Ollama release；再建 Root Application，把一组应用交给 app-of-apps 管理。

**环境**：已完成 [Argo CD：用 Git 管理集群](/tech/argocd-lab)，`argocd` CLI 可用；有权限创建 Application。

**步骤 1 · 准备仓库**

把本仓库的 `labs/homelab/` 复制到你的 Git 仓库，或者直接 fork 本仓库。下文的 `repoURL` 换成你自己的地址。

**步骤 2 · 创建一个多源 Application**

Helm chart 在 chart 仓库，values 在 Git 仓库，所以要用 `sources` 多源：

```yaml [labs/homelab/gitops/apps/10-ollama.yaml]
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: homelab-ollama
  namespace: argocd
spec:
  project: default
  sources:
    - repoURL: https://otwld.github.io/ollama-helm/
      chart: ollama
      targetRevision: 1.96.0
      helm:
        valueFiles:
          - $values/labs/homelab/ai/ollama-values.yaml
    - repoURL: https://github.com/Jas0n0ss/k8s-handbook.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: ai
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

```bash
kubectl apply -f labs/homelab/gitops/apps/10-ollama.yaml
argocd app get homelab-ollama
```

预期状态 `Synced`、`Healthy`。Argo CD 会渲染 chart、注入 values，再 apply 到 `ai` 命名空间。`$values` 是第二个 source 的 `ref`，`valueFiles` 的路径相对于该仓库根目录。

**步骤 3 · 建 Root Application**

```yaml [labs/homelab/gitops/root-app.yaml]
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: homelab-root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Jas0n0ss/k8s-handbook.git
    targetRevision: main
    path: labs/homelab/gitops/apps
    directory:
      recurse: true
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

```bash
kubectl apply -f labs/homelab/gitops/root-app.yaml
argocd app get homelab-root
```

Root Application 不直接部署业务，它只负责创建 `apps/` 下的子 Application。这样加一个应用只需要提交一个 YAML，不用改 Argo CD 的启动参数。

**步骤 4 · 用 sync-wave 控制顺序**

命名空间、数据库、应用之间是有依赖的。在资源上加 `argocd.argoproj.io/sync-wave` 注解，数字小的先同步：

```yaml
metadata:
  name: ai
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
---
metadata:
  name: immich-pg
  annotations:
    argocd.argoproj.io/sync-wave: "0"
---
metadata:
  name: immich
  annotations:
    argocd.argoproj.io/sync-wave: "1"
```

Application 级别的顺序则是在 `apps/` 里的 Application 上加同一个注解。不要把所有资源都设成同一波次，否则数据库 Pod 还没 Ready，应用就开始连库，Argo CD 只会看到一堆 `CrashLoopBackOff`。

**步骤 5 · 验证漂移与回滚**

手动改一个副本数，观察 Argo CD 把它改回去：

```bash
kubectl -n ai scale deploy/ollama --replicas=0
argocd app get homelab-ollama --refresh
```

`selfHeal: true` 会把副本数拉回 Git 里的值。回滚用历史版本：

```bash
argocd app history homelab-ollama
argocd app rollback homelab-ollama <ID>
```

## 密钥怎么放

Git 里只能放「加密后的 Secret」或「引用外部 Secret 的声明」。三种常见方案：

| 方案 | 工作方式 | 适合 |
| --- | --- | --- |
| Sealed Secrets | 用集群公钥加密，提交 SealedSecret CR | 小集群、单仓库 |
| External Secrets | 从 Vault/云 Secrets 拉取，生成 Secret | 已有密钥管理系统 |
| SOPS + age/KMS | 加密 values 文件，Argo CD 插件解密 | 多环境、GitOps 纯度高 |

**不要**把 `ChangeMe-*` 以外的真实密码、Token、私钥提交到公开仓库。即使是私有仓库，也建议加密：仓库权限、备份、CI 日志都可能泄露。

## 升级与重建

**升级一个应用**：

1. 改 `targetRevision`（chart 版本）或 values。
2. 本地 `helm template` 或 `argocd app diff` 预览。
3. 提交 PR，合并后由 Argo CD 同步。
4. 看 `argocd app get` 的 `Health` 与 Pod 事件。
5. 失败就 `argocd app rollback`，不要在集群里手工 `helm upgrade` 制造漂移。

**换机器重建**：

1. 装集群、CNI、MetalLB、Traefik、cert-manager、StorageClass。
2. 装 Argo CD，apply Root Application。
3. 等所有 Application `Synced`。
4. 恢复数据：数据库 dump、PVC 备份、对象存储。
5. 最后切 DNS（AdGuard / Cloudflared），避免重建期间全家断网。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `OutOfSync` 但 Pod 正常 | chart 生成的字段与集群默认值不同 | 配 `ignoreDifferences`，不要盲目 `--force` |
| 同步卡在 PVC | PVC 有 `helm.sh/resource-policy: keep`，删除后重建同名 | 加 `Replace=true` 或手工处理 PVC |
| Application `Unknown` | 目标仓库不可达或 path 写错 | `argocd repo list`、检查 `path` |
| 数据库先于命名空间 | 没有 sync-wave | 给 Namespace 加 `-1`，数据库 `0`，应用 `1` |
| CRD 未就绪 | Operator 与 CR 同时同步 | 把 CRD/Operator 放前一波次，或分两个 Application |
| 回滚后数据不对 | 只回滚了 Deployment，没回滚数据库迁移 | 数据库变更必须向前兼容，回滚前先备份 |

## 小结

- GitOps 的价值是「可解释」：每个应用的版本、values、变更历史都在 Git 里。
- 一个 Application 管一个应用，Root Application 管一组 Application；不要把所有东西塞进一个 Application。
- 顺序靠 sync-wave，密钥靠 Sealed Secrets/External Secrets，回滚靠 Git 历史。
- 重建流程要包含数据恢复和 DNS 切换，代码同步只是其中一步。

## 延伸阅读

- [Argo CD：用 Git 管理集群](/tech/argocd-lab)
- [GitOps 与渐进式发布](/tech/gitops)
- [Sealed Secrets / External Secrets](/tech/policy-secrets)
- [Velero 备份与恢复](/platform/backup)
