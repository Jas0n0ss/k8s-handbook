---
level: "L4 · 实战"
difficulty: "实战"
duration: "65 分钟"
prereq: "Argo CD 基础、Kustomize、Argo Rollouts"
---

# GitOps 与渐进式发布：让集群只从 Git 收敛

> CI 把新 tag 写进部署仓库，接下来必须有人把它变成集群里的副本。这个人不是运维，是 Argo CD。本章的重点不是「装 Argo CD」，而是三件容易做错的事：Application 怎么组织、overlay 怎么只改该改的字段、Argo Rollouts 和 Argo CD 同时改 Istio 资源时怎么不打架。

先看收敛链路：

```mermaid
%% title: GitOps 收敛与金丝雀发布
flowchart TD
  ci["CI<br/>更新镜像 tag"]:::backend
  repo[("shop-deploy<br/>base + overlays")]:::database
  root["root-app<br/>App of Apps"]:::frontend
  argo["Argo CD<br/>sync · selfHeal"]:::cloud
  rollout["Argo Rollouts<br/>金丝雀步骤"]:::messagebus
  istio[("Istio<br/>流量权重")]:::database
  prom["Prometheus<br/>成功率分析"]:::security
  pods["order-service Pod"]:::backend

  ci -->|"提交 tag"| repo
  root -->|"声明应用"| argo
  repo -->|"期望状态"| argo
  argo -->|"部署"| rollout
  argo -.->|"selfHeal"| pods
  rollout -->|"设置权重"| istio
  rollout -->|"查询指标"| prom
  prom -.->|"失败中止"| istio
  istio -->|"分流"| pods
```

## 你将学到

- App of Apps 与 ApplicationSet 的取舍，为什么本文用前者
- Kustomize base/overlay 的分层，以及 CI 只改 `images[].newTag` 的约定
- Argo CD 的 sync wave、`ignoreDifferences`、`selfHeal` 各自解决什么问题
- Argo Rollouts + Istio 的金丝雀流程：权重、暂停、Prometheus 分析
- 晋级（dev → staging → prod）与回滚（Git revert / `argocd app rollback`）
- 漂移检测与「手工改集群被自动纠正」的现场演示

## 部署仓库长什么样

```text
shop-deploy/
├── argocd/
│   ├── project.yaml           AppProject：限制仓库与目标命名空间
│   ├── root-app.yaml          App of Apps 根应用
│   └── apps/
│       ├── dev.yaml
│       ├── staging.yaml
│       └── prod.yaml
└── apps/shop/
    ├── base/                  四个服务、Service、NetworkPolicy、Istio、Ingress
    └── overlays/
        ├── dev/               replicas=1、环境标签
        ├── staging/           replicas=2
        └── prod/              replicas=3、手动同步
```

清单在 [`gitops/shop-deploy/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/gitops/shop-deploy)。

## 为什么用 App of Apps

| 方式 | 适合 | 代价 |
| --- | --- | --- |
| 手工创建 Application | 一两个应用 | 无法自举 |
| App of Apps | 应用数量固定、需要显式环境 | 根应用本身要手工 apply 一次 |
| ApplicationSet | 环境/集群动态生成、矩阵 | 模板复杂，排查要多看一层 |

本文只有三个环境，且每个环境的差异（副本数、环境变量）明确，App of Apps 更直观。根应用只做一件事：监听 `argocd/apps/` 目录，发现新的 Application 就创建。

```yaml [gitops/shop-deploy/argocd/root-app.yaml]
spec:
  project: shop
  source:
    repoURL: http://gitea-http.gitea.svc.cluster.local:3000/shop/shop-deploy.git
    targetRevision: main
    path: argocd/apps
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

安装：

```bash
kubectl apply -f labs/delivery/fullstack/gitops/shop-deploy/argocd/project.yaml
kubectl apply -f labs/delivery/fullstack/gitops/shop-deploy/argocd/root-app.yaml
```

预期：

```bash
kubectl -n argocd get applications
```

```text
NAME          SYNC STATUS   HEALTH STATUS
shop-root     Synced        Healthy
shop-dev      Synced        Healthy
```

`argocd/apps/` 里只放 `dev.yaml`。`argocd/examples/` 下的 staging/prod 是模板：真实环境应一个环境一个 namespace（`shop-dev`、`shop-staging`、`shop-prod`），否则三个 Application 会同时改同一批资源，互相覆盖副本数和镜像 tag。

## base 与 overlay 的边界

base 只放「所有环境都一样」的东西：镜像名（tag 是占位）、端口、探针、securityContext、NetworkPolicy、Istio 策略。overlay 只放差异：

```yaml [gitops/shop-deploy/apps/shop/overlays/dev/kustomization.yaml]
resources:
  - ../../base
replicas:
  - name: web
    count: 1
images:
  - name: harbor.home.arpa/shop/order-service
    newTag: bootstrap
patches:
  - target:
      group: argoproj.io
      version: v1alpha1
      kind: Rollout
      name: order-service
    patch: |-
      - op: replace
        path: /spec/replicas
        value: 1
```

注意 Rollout 的副本数不能用 Kustomize 的 `replicas` 转换器（它只认识 Deployment/StatefulSet），要用 JSON Patch 显式改。

本地渲染验证：

```bash
kubectl kustomize labs/delivery/fullstack/gitops/shop-deploy/apps/shop/overlays/dev | \
  yq 'select(.kind == "Rollout") | .spec.replicas'
```

## CI 只改一个字段

部署仓库的 `overlays/*/kustomization.yaml` 里固定有四项：

```yaml
images:
  - name: harbor.home.arpa/shop/web
    newTag: bootstrap
  - name: harbor.home.arpa/shop/order-service
    newTag: bootstrap
  - name: harbor.home.arpa/shop/payment-service
    newTag: bootstrap
  - name: harbor.home.arpa/shop/inventory-service
    newTag: bootstrap
```

CI 的 `gitops-update-image` 只改匹配 `name` 的那一项的 `newTag`。约束越窄，冲突越少：

- 不改 `kustomization.yaml` 的其他字段；
- 不改 base；
- 不动其他服务的 tag。

如果两个服务同时构建，两个 commit 会竞争同一个文件。Kustomize 的 `images` 是列表，Git 能自动合并不同项；但 `yq -i` 写回会重排格式，仍可能冲突。生产可以把每个服务的 tag 拆到独立的 `images/<service>.yaml`，用 `resources` 聚合。

## 同步顺序：sync wave

base 里的资源有依赖：Namespace 先于一切，Istio 策略要在 Pod 之前，PodMonitor 要在 Prometheus CRD 之后。

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-wave: "-10"   # Namespace
    argocd.argoproj.io/sync-wave: "0"     # 工作负载
    argocd.argoproj.io/sync-wave: "10"    # 监控
```

Argo CD 按 wave 从小到大同步，同一 wave 内并行。注意：

- **CRD 必须在 Application 之前安装**。Argo CD 不会替你装 Istio/Prometheus Operator 的 CRD；这些属于平台层，先装。
- wave 只保证顺序，不保证健康。工作负载起来慢，后面的 ServiceMonitor 仍会先创建，只是不会立刻抓到数据。

## 与 Argo Rollouts 共存的 `ignoreDifferences`

这是最容易踩的坑。`DestinationRule` 的 `subsets` 和 `VirtualService` 的 `route` 由 Rollout 控制器在发布过程中持续改写：

```yaml [gitops/shop-deploy/argocd/apps/dev.yaml]
ignoreDifferences:
  - group: networking.istio.io
    kind: VirtualService
    jsonPointers:
      - /spec/http/0/route
  - group: networking.istio.io
    kind: DestinationRule
    jsonPointers:
      - /spec/subsets
```

不加这段，Argo CD 会看到「Git 里是 100/0，集群里是 90/10」，判定 OutOfSync，然后 `selfHeal` 把权重改回去；Rollout 又改回来，形成循环。结果是灰度永远推不动，两边日志都在刷。

同理，Rollout 自己的 `/spec/template` 在更新时也会变，但那属于 Git 期望状态，不需要 ignore。

## 金丝雀发布

`order-service` 用 Rollout 而不是 Deployment：

```yaml [gitops/shop-deploy/apps/shop/base/13-order-rollout.yaml（节选）]
strategy:
  canary:
    stableService: order-service-stable
    canaryService: order-service-canary
    trafficRouting:
      istio:
        virtualService:
          name: order-service
          routes: [primary]
        destinationRule:
          name: order-service
          stableSubsetName: stable
          canarySubsetName: canary
    steps:
      - setWeight: 10
      - pause: {duration: 30s}
      - analysis:
          templates:
            - templateName: order-success-rate
      - setWeight: 50
      - pause: {duration: 30s}
      - setWeight: 100
```

执行一次发布：

```bash
kubectl argo rollouts -n shop set image order-service \
  order-service=harbor.home.arpa/shop/order-service:<new-sha>
kubectl argo rollouts -n shop get rollout order-service --watch
```

预期：

```text
NAME            STATUS        STRATEGY   STEP   WEIGHT   READY   UP-TO-DATE
order-service   Progressing   Canary     2      10       3/3     1
```

分析模板查询 Prometheus：

```yaml
successCondition: result[0] >= 0.95
provider:
  prometheus:
    address: http://prometheus-kube-prometheus-prometheus.observability.svc:9090
    query: |
      sum(rate(http_server_requests_seconds_count{
        namespace="shop", application="order-service", status=~"2.."
      }[2m]))
      /
      clamp_min(sum(rate(http_server_requests_seconds_count{
        namespace="shop", application="order-service"
      }[2m])), 0.001)
```

失败时 Rollout 自动 abort，权重回到 stable：

```bash
kubectl argo rollouts -n shop get rollout order-service
kubectl argo rollouts -n shop abort order-service   # 手工中止
```

## 晋级与回滚

本文的晋级方式是 **Git 提交**：

```bash
# 把 dev 验证过的 tag 写进 staging
yq -i '(.images[] | select(.name == "harbor.home.arpa/shop/order-service")).newTag = "9f2c1d0e"' \
  apps/shop/overlays/staging/kustomization.yaml
git commit -am "chore(staging): promote order-service"
git push
```

回滚有三条路，代价不同：

| 方式 | 速度 | 结果 |
| --- | --- | --- |
| `git revert` 那个 bump commit | 一个同步周期 | 审计最清晰，推荐 |
| `argocd app rollback shop-dev <revision>` | 立即 | 只回滚 Argo CD 的应用历史，Git 仍是新的 |
| `argocd app set --revision <sha>` | 立即 | 临时指向旧 commit，容易忘记改回 |

生产建议只用第一种。Argo CD 的 rollback 适合「止血」，事后必须补一个 revert commit，否则下次同步又回到坏版本。

## 漂移检测现场

```bash
kubectl -n shop scale deploy/web --replicas=5
```

等 30–60 秒（或点 Refresh），Argo CD 会发现副本数偏离并改回 overlay 里的值。查看：

```bash
kubectl -n shop get deploy web -o jsonpath='{.spec.replicas}'
```

预期回到 `1`（dev）。如果没回，检查：

- Application 是否 `selfHeal: true`；
- 是否有 HPA 在改副本（HPA 与 Git 管理副本数会冲突，本文把 HPA 的 minReplicas 设成和 base 一致，但仍建议生产只保留一个副本数来源）；
- 是否有别的控制器（Rollout、VPA）在改。

## 镜像更新：CI 提交 vs Image Updater

| 方式 | 优点 | 缺点 |
| --- | --- | --- |
| CI 提交 tag（本文） | 与构建强关联，可审计 | CI 需要部署仓库写权限 |
| Argo CD Image Updater | CI 不需要写 Git | 引入新控制器，tag 正则要小心 |
| 固定 digest + Renovate | 供应链最清晰 | 流程复杂，学习成本高 |

演示用 CI 提交，因为它能把「构建成功」和「部署意图」绑定在同一个流水线里。生产团队多时，Image Updater 更省权限。

## 排错

**Argo CD 一直 OutOfSync，但 diff 是空的**

可能是 `ignoreDifferences` 太宽，或者 CRD 的默认值被服务端填充。看 `app diff --local`：

```bash
argocd app diff shop-dev --local ./apps/shop/overlays/dev
```

**Rollout 卡在 10% 不动**

分析模板查询失败（Prometheus 地址错、指标名不对），或 `pause` 没有设置 duration 且没人 promote。先看：

```bash
kubectl -n shop describe rollout order-service
kubectl -n shop get analysisrun
```

**同步后 Pod 起不来，提示 `secret "shop-secrets" not found`**

Secret 不在 Kustomize 里（避免明文入库）。先执行：

```bash
kubectl apply -f labs/delivery/fullstack/gitops/shop-deploy/apps/shop/base/98-shop-secrets.example.yaml
```

**`CreateNamespace=true` 但 Namespace 仍 Missing**

Namespace 是集群级资源，需要在 AppProject 的 `clusterResourceWhitelist` 里允许 `kind: Namespace`。本文已经加了。

## 进阶挑战

1. 把三个环境拆成三个 namespace，用 ApplicationSet 的 list generator 生成。
2. 给 prod 加 SyncWindow，只允许工作日 10:00–18:00 同步。
3. 用 `argocd-image-updater` 替换 CI 的 gitops 步骤，并把 tag 正则限制为 `^[0-9a-f]{40}$`。
4. 给 Rollout 增加 `analysis` 的 `failureLimit` 与 `successfulRunHistoryLimit`，观察历史记录如何影响下一次发布。

## 小结

现在 Git 是唯一事实来源：改副本、改镜像、改 Istio 权重，都必须经过提交。Argo CD 负责收敛，Rollouts 负责放量，`ignoreDifferences` 负责让两者不打架。下一章走到集群外面：域名、TLS、鉴权、限流怎么在 Higress 上落地。
