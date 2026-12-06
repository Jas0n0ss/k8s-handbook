---
level: "L4 · 实战"
difficulty: "进阶"
duration: "45 分钟"
prereq: "Kubernetes 基础、Git、Helm"
verified: "2026-12 · v1.37.0 · kind（CI 端到端）"
---

# 代码仓库与 Webhook：把提交变成事件

> 流水线的起点是「一次提交应该触发什么」，Tekton 只是执行者。仓库怎么拆、分支怎么保护、Webhook 带什么信息、镜像 tag 怎么和提交对应，这四个决定会一直影响到回滚和审计。本章先把 GitLab 和 Harbor 准备好，让下一次 `git push` 能自动创建 PipelineRun。

先看触发链路：

```mermaid
%% title: 从 git push 到 PipelineRun
flowchart TD
  dev(["开发者<br/>git push"]):::external
  gitlab["GitLab<br/>仓库 · Webhook"]:::backend
  listener["EventListener<br/>集群内地址"]:::cloud
  cel{"令牌校验<br/>+ CEL 过滤"}:::security
  binding["TriggerBinding<br/>取 commit SHA"]:::backend
  run["PipelineRun<br/>Tekton"]:::cloud
  robot["Harbor 机器人<br/>仅 push / pull"]:::security
  harbor[("Harbor<br/>项目 shop")]:::database
  deploy[("shop-deploy<br/>部署仓库")]:::database

  dev -->|"git push"| gitlab
  gitlab -->|"webhook"| listener
  listener -->|"过滤事件"| cel
  cel -->|"通过"| binding
  binding -->|"revision"| run
  run -->|"认证"| robot
  robot -->|"push"| harbor
  run -->|"写 tag"| deploy
```


::: tip 实测范围
仓库的 `GitLab E2E` 工作流在 kind 里跑完这一章的整条链路：部署 GitLab 并运行 bootstrap，push 触发 PipelineRun 且 revision 与提交 SHA 一致，令牌错误的 webhook 被拦截器丢弃，gitops 任务用 CI 令牌写回 `shop-deploy`，Argo CD 用只读令牌读到私有仓库。构建、推送 Harbor 与签名需要 Harbor，不在这条工作流里。
:::

## 你将学到

- 多仓库（每服务一仓）与单仓库多模块的取舍
- 复用 Omnibus 清单部署 GitLab，用脚本完成组、仓库与令牌初始化
- GitLab Webhook 的 payload 结构，以及 Tekton 如何校验令牌、筛选事件
- 项目访问令牌：CI 写、Argo CD 读，权限只限部署仓库
- 换成 Gitea / Forgejo 这类轻量 Git 服务时要改哪几处
- Harbor 项目、机器人账号与 `imagePullSecret` 的关系
- 为什么镜像 tag 用 commit SHA，以及 `latest` 会破坏什么

## 仓库怎么拆

| 方式 | 优点 | 代价 | 适合 |
| --- | --- | --- | --- |
| 每服务一仓 | 权限清晰、流水线简单、独立发版 | 跨服务改动要开多个 MR | 本文（4 个服务 + 1 个部署仓） |
| 单仓多模块 | 一次提交改多个服务，依赖好管 | 需要路径过滤，CI 要决定构建哪些模块 | 小团队、强耦合 |

本文采用**五个仓库**：

```text
shop/order-service       Java 服务
shop/payment-service     Go 服务
shop/inventory-service   Rust 服务
shop/web                 Go 静态站 + BFF
shop/shop-deploy         Kustomize + Argo CD Application
```

代码仓库和部署仓库分开是一条硬约束：代码仓库的提交触发构建，部署仓库的提交触发部署。两者混在一起，会出现「改了代码但还没构建完，Argo CD 已经把新 tag 同步上去」的竞态。

## 安装 GitLab

GitLab 社区版是自托管 Git 平台里用得最多的一个：仓库、合并请求、权限、Webhook、CI 都在一个产品里。本实战直接复用 [GitLab 平台部署](/delivery/gitlab) 的 Omnibus 清单，用 kustomize 做三处调整：入口交给 Higress、去掉 SSH 的 LoadBalancer、数据卷放 Longhorn。清单在 [`labs/delivery/fullstack/platform/gitlab/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/platform/gitlab)。

```yaml [platform/gitlab/kustomization.yaml（节选）]
resources:
  - ../../../gitlab
patches:
  - patch: |-
      $patch: delete
      apiVersion: networking.k8s.io/v1
      kind: Ingress
      metadata:
        name: gitlab
        namespace: gitlab
```

部署前先改 `labs/delivery/gitlab/01-secret.yaml` 里的初始 root 密码，然后：

```bash
kubectl apply -k labs/delivery/fullstack/platform/gitlab
kubectl -n gitlab rollout status statefulset/gitlab --timeout=20m
```

Omnibus 首次启动要初始化 PostgreSQL、Redis 和 Rails，通常要 5 到 10 分钟。资源上它比 Gitea 重得多，至少给 4C / 8G，最好放独立节点。

验证：

```bash
curl -s http://gitlab.home.arpa/-/readiness | jq '.status'
```

```json
"ok"
```

浏览器打开 `http://gitlab.home.arpa`，用 `root` 和 Secret 里的密码登录。

## 创建仓库、推送代码、配置 Webhook

```bash
cd labs/delivery/fullstack/platform/gitlab
./bootstrap.sh
```

脚本做六件事：

1. 用 `gitlab-rails runner` 生成一个 7 天有效的 root 引导令牌，后续 API 调用都用它；
2. 打开 `allow_local_requests_from_web_hooks_and_services`：GitLab 默认禁止 webhook 请求内网地址，而 EventListener 只有集群内地址；
3. 创建 `shop` 组、4 个服务仓库和 `shop-deploy`；
4. 把 `services/` 与 `gitops/shop-deploy/` 推到 `main`；
5. 给每个服务仓库加 push Webhook（只推 `main`），随机生成的令牌存进 `shop-pipelines/gitlab-webhook`，目标是：

```text
http://el-shop-listener.shop-pipelines.svc.cluster.local:8080
```

6. 给 `shop-deploy` 建两个项目访问令牌：`tekton-ci`（`write_repository`）写入 `ci-secrets/git-token`，`argocd`（`read_repository`）写成 Argo CD 的仓库凭据 `argocd/repo-shop-deploy`。

EventListener 是**集群内地址**，不暴露到公网。生产再加 NetworkPolicy，见[安全边界](#安全边界)。

仓库创建后可以手工验证：

```bash
TOKEN=<个人访问令牌>
curl -s -H "PRIVATE-TOKEN: $TOKEN" \
  http://gitlab.home.arpa/api/v4/projects/shop%2Forder-service | jq '{name,default_branch,http_url_to_repo}'
```

## Webhook payload 里有什么

GitLab 的 push 事件带 `X-Gitlab-Event: Push Hook` 与 `X-Gitlab-Token` 两个头，正文是一段 JSON，Tekton 只需要其中几个字段：

```json
{
  "object_kind": "push",
  "ref": "refs/heads/main",
  "after": "9f2c1d0e...",
  "project": {
    "path_with_namespace": "shop/order-service",
    "git_http_url": "http://gitlab.home.arpa/shop/order-service.git"
  },
  "commits": [
    {"id": "9f2c1d0e...", "message": "feat: add idempotency"}
  ]
}
```

EventListener 串两个拦截器：

```yaml [ci/tekton/07-eventlistener.yaml（节选）]
- name: order-service
  interceptors:
    - ref: {name: gitlab, kind: ClusterInterceptor}
      params:
        - name: secretRef
          value: {secretName: gitlab-webhook, secretKey: token}
        - name: eventTypes
          value: ["Push Hook"]
    - ref: {name: cel, kind: ClusterInterceptor}
      params:
        - name: filter
          value: >-
            body.project.path_with_namespace == 'shop/order-service' &&
            body.ref == 'refs/heads/main'
```

- `gitlab` 拦截器比对 `X-Gitlab-Token`，令牌不对直接丢弃；`eventTypes` 排除 Tag、MR 等事件；
- `project.path` 决定用哪套构建参数；
- `ref` 只接受 `main`，避免特性分支把镜像推进仓库。

TriggerBinding 只取 commit SHA：

```yaml [ci/tekton/06-triggers.yaml（节选）]
spec:
  params:
    - name: revision
      value: $(body.after)
```

> 为什么不用 `body.project.git_http_url`？它用的是 `external_url` 里的外部域名 `gitlab.home.arpa`，集群内 CoreDNS 不一定能解析。EventListener 里把每个仓库的**集群内地址** `http://gitlab.gitlab.svc.cluster.local/shop/<repo>.git` 写死，少一层 DNS 依赖。

## 换成 Gitea 或 Forgejo

资源紧张时可以换成轻量的 Gitea 或 Forgejo，改三处：

| 项 | GitLab | Gitea / Forgejo |
| --- | --- | --- |
| 事件校验 | `gitlab` 拦截器比对 `X-Gitlab-Token` | `cel` 按 `X-Gitea-Event` 过滤，签名校验需自定义拦截器 |
| 仓库名字段 | `body.project.path_with_namespace`（如 `shop/web`） | `body.repository.name` |
| 克隆地址 | `http://gitlab.gitlab.svc.cluster.local/shop/x.git` | `http://<release>-http.<ns>.svc.cluster.local:3000/shop/x.git` |

反过来，团队已经在用 GitLab CI 时，也可以不装 Tekton：等价的流水线放在 [`ci/gitlab/.gitlab-ci.yml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/ci/gitlab/.gitlab-ci.yml)，阶段与 Tekton 一一对应：test → sonar → build → scan → gitops。

## Harbor：项目与机器人账号

Harbor 的安装在 [Harbor 章节](/platform/harbor)，本实战的差异只有三点：Higress 转发、Longhorn 存储、项目 `shop`。

```bash
cd labs/delivery/fullstack/platform/harbor
./bootstrap.sh
```

脚本创建：

- 项目 `shop`（私有）
- 机器人 `robot$ci`，权限只有 repository push/pull、tag create、artifact read
- `harbor-pull` Secret，写入 `shop`、`shop-pipelines`、`observability`
- `harbor-push` Secret（Tekton 的 Buildah 用）
- `ci-secrets` 中的 `harbor-username` / `harbor-password`

GitLab 那一步还会创建 `tekton-ci` 令牌并写入 `ci-secrets/git-token`，Sonar 那一步写入 `sonar-auth`。这三个脚本合起来把 CI 凭证补齐，不需要手工拼 Secret。

## 镜像 tag 策略

| 策略 | 可追溯 | 可回滚 | 问题 |
| --- | --- | --- | --- |
| `latest` | 否 | 否 | 不知道线上跑的是哪个提交 |
| 日期时间 | 弱 | 弱 | 同一天多次构建会覆盖 |
| commit SHA | 是 | 是 | tag 长，不影响使用 |
| digest | 最强 | 是 | 人不可读，适合生产锁定 |

本文用 **commit SHA**：

```text
harbor.home.arpa/shop/order-service:9f2c1d0e4b7a...
```

好处是从 Pod 的镜像 tag 可以直接 `git show` 出代码；坏处是 Harbor 里 tag 数量增长快，需要保留策略：

```bash
# Harbor 项目 → 策略 → 保留策略：保留最近 30 个 tag，其余删除
```

生产更稳妥的做法是**同时记录 digest**：tag 给人看，digest 给 Argo CD 和审计用。Buildah 任务已经输出 `digest` result，后续可以把 digest 写进部署仓库的注解。

## 第一次提交

仓库就绪后，改一行代码验证链路：

```bash
git clone http://gitlab.home.arpa/shop/order-service.git /tmp/order-service
cd /tmp/order-service
sed -i 's/max-qty: 3/max-qty: 4/' src/main/resources/application.yml || true
git commit -am "chore: bump max qty"
git push
```

预期几秒后出现 PipelineRun：

```bash
kubectl -n shop-pipelines get pipelineruns -w
```

```text
NAME                       SUCCEEDED   REASON
order-service-5xk2m        Unknown     Running
```

如果没有任何 PipelineRun，按顺序查：

```bash
# GitLab：项目 → 设置 → Webhooks → 编辑 → 最近事件，能看到每次投递的状态码与响应
kubectl -n shop-pipelines get eventlistener,triggertemplate,triggerbinding
kubectl -n shop-pipelines logs -l eventlistener=shop-listener --tail=50
```

## 安全边界

- **Webhook 只在集群内可达**。EventListener 是 ClusterIP，GitLab 与它在同一集群；`gitlab` 拦截器再校验一次令牌。
- **分支保护**：`main` 只允许通过 MR 合并；Force push 关闭。
- **令牌最小权限**：`git-token` 是 `shop-deploy` 的项目访问令牌，只对这一个仓库有写权限；Argo CD 用的令牌只读。引导用的 root 令牌 7 天后过期。
- **机器人账号**：只推拉 `shop` 项目，不能删除仓库或改配置。
- **Harbor 保留策略**：避免磁盘被历史 tag 吃满。
- **不要把 `.env`、kubeconfig、机器人密码提交到 Git**。演示用的 `ChangeMe-*` 只是占位符。

## 常见问题

**Webhook 返回 202 但没有 PipelineRun**

EventListener 的 CEL 过滤失败。看 EventListener 日志里的 `filter` 结果，确认 `body.repository.name` 与触发器里的名字完全一致（区分大小写）。

**Webhook 投递报 `Requests to the local network are not allowed`**

GitLab 默认禁止 webhook 请求内网地址。bootstrap 脚本会打开这个开关；手工配置时在「管理 → 设置 → 网络 → 出站请求」里勾选允许本地网络。

**EventListener 日志里出现 `Invalid X-Gitlab-Token`**

webhook 里的令牌与 `shop-pipelines/gitlab-webhook` 不一致。重新运行 `platform/gitlab/bootstrap.sh`，它会用 Secret 里的值重建 webhook。

**Tekton 克隆失败**

`external_url` 是外部域名，但 Tekton 在集群内用内部地址。检查 `ci/tekton/07-eventlistener.yaml` 里的 `repo-url`，不要依赖 DNS。

**Harbor push 报 `x509: certificate signed by unknown authority`**

节点 containerd 没信任 Harbor 的证书。按 [Harbor 章节](/platform/harbor) 把 CA 放到 `/etc/containerd/certs.d/harbor.home.arpa/ca.crt`，重启 containerd。

**镜像拉取失败 `401 Unauthorized`**

`harbor-pull` Secret 的 robot 密码过期或被轮换。重新跑 `platform/harbor/bootstrap.sh`，并确认 Deployment 的 `imagePullSecrets` 指向它。

## 进阶挑战

1. 把 `shop-deploy` 的写权限收窄到一个 deploy key，只允许 CI 推 `main`。
2. 给 EventListener 加一条 NetworkPolicy，只允许 `gitlab` 命名空间访问 8080 端口，再用 `curl` 从别的命名空间验证请求被拒。
3. 把「仓库 → 语言 / Dockerfile / 镜像名」的映射从 EventListener 里挪到 ConfigMap，减少新增服务时改 YAML 的次数。

## 小结

到这里，提交已经能变成事件，镜像仓库也有了最小权限的机器人账号。下一章把事件变成一条真正的流水线：先测试，再扫描，构建后立刻扫镜像，最后只把 SHA tag 写进部署仓库。
