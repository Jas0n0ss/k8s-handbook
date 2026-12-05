---
level: "L4 · 实战"
difficulty: "进阶"
duration: "45 分钟"
prereq: "Kubernetes 基础、Git、Helm"
---

# 代码仓库与 Webhook：把提交变成事件

> 流水线的起点是「一次提交应该触发什么」，Tekton 只是执行者。仓库怎么拆、分支怎么保护、Webhook 带什么信息、镜像 tag 怎么和提交对应，这四个决定会一直影响到回滚和审计。本章先把 Gitea 和 Harbor 准备好，让下一次 `git push` 能自动创建 PipelineRun。

先看触发链路：

```mermaid
%% title: 从 git push 到 PipelineRun
flowchart TD
  dev(["开发者<br/>git push"]):::external
  gitea["Gitea<br/>仓库 · Webhook"]:::backend
  listener["EventListener<br/>集群内地址"]:::cloud
  cel{"CEL 过滤"}:::security
  binding["TriggerBinding<br/>取 commit SHA"]:::backend
  run["PipelineRun<br/>Tekton"]:::cloud
  robot["Harbor 机器人<br/>仅 push / pull"]:::security
  harbor[("Harbor<br/>项目 shop")]:::database
  deploy[("shop-deploy<br/>部署仓库")]:::database

  dev -->|"git push"| gitea
  gitea -->|"webhook"| listener
  listener -->|"过滤事件"| cel
  cel -->|"通过"| binding
  binding -->|"revision"| run
  run -->|"认证"| robot
  robot -->|"push"| harbor
  run -->|"写 tag"| deploy
```

## 你将学到

- 多仓库（每服务一仓）与单仓库多模块的取舍
- Gitea 的最小安装、管理员初始化与仓库创建
- Gitea Webhook 的 payload 结构，以及 Tekton EventListener 如何筛选
- GitLab 作为替代方案时需要改哪三处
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

## 安装 Gitea

清单在 [`labs/delivery/fullstack/platform/gitea/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/platform/gitea)。

```bash
helm repo add gitea-charts https://dl.gitea.com/charts/
helm repo update
```

```bash
helm upgrade --install gitea gitea-charts/gitea -n gitea --create-namespace \
  -f labs/delivery/fullstack/platform/gitea/values.yaml
```

关键 values：

```yaml [platform/gitea/values.yaml]
gitea:
  admin:
    username: shopadmin
    password: ChangeMe-Gitea
  config:
    server:
      ROOT_URL: http://gitea.home.arpa/
      DISABLE_SSH: true
    database:
      DB_TYPE: sqlite3
    service:
      DISABLE_REGISTRATION: true
```

实验环境用 SQLite 足够；生产换成 PostgreSQL 或 MySQL，并把 `persistence.storageClass` 指向 Longhorn。

验证：

```bash
kubectl -n gitea rollout status deploy/gitea --timeout=5m
curl -s http://gitea.home.arpa/api/v1/version
```

预期输出类似：

```json
{"version":"1.24.3"}
```

浏览器打开 `http://gitea.home.arpa`，用 `shopadmin` / `ChangeMe-Gitea` 登录，改掉初始密码。

## 创建仓库、推送代码、配置 Webhook

```bash
cd labs/delivery/fullstack/platform/gitea
./bootstrap.sh
```

脚本做四件事：

1. 等 Gitea API 就绪；
2. 创建 4 个服务仓库和 `shop-deploy`；
3. 把 `services/` 与 `gitops/shop-deploy/` 推到 `main`；
4. 给每个服务仓库加 push Webhook，指向：

```text
http://el-shop-listener.tekton-pipelines.svc.cluster.local:8080
```

这是**集群内地址**。EventListener 不暴露到公网，只有 Gitea 能访问。生产再加 NetworkPolicy 与入口鉴权，见[安全边界](#安全边界)。

仓库创建后可以手工验证：

```bash
curl -s -u shopadmin:ChangeMe-Gitea \
  http://gitea.home.arpa/api/v1/repos/shop/order-service | jq '{name,default_branch,clone_url}'
```

## Webhook payload 里有什么

Gitea 的 push 事件是一段 JSON，Tekton 只需要其中几个字段：

```json
{
  "ref": "refs/heads/main",
  "after": "9f2c1d0e...",
  "repository": {
    "name": "order-service",
    "clone_url": "http://gitea-http.gitea.svc.cluster.local:3000/shop/order-service.git"
  },
  "commits": [
    {"id": "9f2c1d0e...", "message": "feat: add idempotency"}
  ]
}
```

EventListener 用 CEL 做三个判断：

```yaml [ci/tekton/07-eventlistener.yaml（节选）]
- name: order-service
  interceptors:
    - ref: {name: cel, kind: ClusterInterceptor}
      params:
        - name: filter
          value: >-
            header.match('X-Gitea-Event', 'push') &&
            body.repository.name == 'order-service' &&
            body.ref == 'refs/heads/main'
```

- `X-Gitea-Event` 排除 ping、issues 等事件；
- `repository.name` 决定用哪套构建参数；
- `ref` 只接受 `main`，避免特性分支把镜像推进仓库。

TriggerBinding 只取 commit SHA：

```yaml [ci/tekton/06-triggers.yaml（节选）]
spec:
  params:
    - name: revision
      value: $(body.after)
```

> 为什么不用 `body.repository.clone_url`？Gitea 的 `ROOT_URL` 是外部域名 `gitea.home.arpa`，集群内 CoreDNS 不一定能解析。EventListener 里把每个仓库的**集群内地址**写死，少一层 DNS 依赖。

## 换成 GitLab

已有的 GitLab 可以直接用，只需改三处：

| 项 | Gitea | GitLab |
| --- | --- | --- |
| 事件头 | `X-Gitea-Event` | `X-Gitlab-Event` |
| 克隆地址 | `http://gitea-http.gitea.svc.../shop/x.git` | `http://gitlab.../shop/x.git` |
| 流水线 | Tekton EventListener | `.gitlab-ci.yml` |

GitLab 的安装见 [GitLab 平台部署](/delivery/gitlab)。CI 的等价实现放在 [`ci/gitlab/.gitlab-ci.yml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/ci/gitlab/.gitlab-ci.yml)，阶段与 Tekton 一一对应：test → sonar → build → scan → gitops。

如果 GitLab 在集群外，Webhook 的目标要改成 Higress 暴露的地址，并且**必须**加鉴权，否则任何人都能触发构建。

## Harbor：项目与机器人账号

Harbor 的安装在 [Harbor 章节](/platform/harbor)，本实战的差异只有三点：Higress 转发、Longhorn 存储、项目 `shop`。

```bash
cd labs/delivery/fullstack/platform/harbor
./bootstrap.sh
```

脚本创建：

- 项目 `shop`（私有）
- 机器人 `robot$ci`，权限只有 repository push/pull、tag create、artifact read
- `harbor-pull` Secret，写入 `shop`、`tekton-pipelines`、`observability`
- `harbor-push` Secret（Tekton 的 Buildah 用）
- `ci-secrets` 中的 `harbor-username` / `harbor-password`

Gitea 那一步还会创建 `tekton-ci` token 并写入 `ci-secrets/git-token`，Sonar 那一步写入 `sonar-auth`。这三个脚本合起来把 CI 凭证补齐，不需要手工拼 Secret。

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
git clone http://gitea.home.arpa/shop/order-service.git /tmp/order-service
cd /tmp/order-service
sed -i 's/max-qty: 3/max-qty: 4/' src/main/resources/application.yml || true
git commit -am "chore: bump max qty"
git push
```

预期几秒后出现 PipelineRun：

```bash
kubectl -n tekton-pipelines get pipelineruns -w
```

```text
NAME                       SUCCEEDED   REASON
order-service-5xk2m        Unknown     Running
```

如果没有任何 PipelineRun，按顺序查：

```bash
kubectl -n gitea logs deploy/gitea --tail=50 | grep -i webhook
kubectl -n tekton-pipelines get eventlistener,triggertemplate,triggerbinding
kubectl -n tekton-pipelines logs -l eventlistener=shop-listener --tail=50
```

## 安全边界

- **Webhook 只在集群内可达**。EventListener 是 ClusterIP，Gitea 与它在同一集群。
- **分支保护**：`main` 只允许通过 MR 合并；Force push 关闭。
- **令牌最小权限**：`git-token` 只对 `shop-deploy` 有写权限，不能改代码仓库。
- **机器人账号**：只推拉 `shop` 项目，不能删除仓库或改配置。
- **Harbor 保留策略**：避免磁盘被历史 tag 吃满。
- **不要把 `.env`、kubeconfig、机器人密码提交到 Git**。演示用的 `ChangeMe-*` 只是占位符。

## 常见问题

**Webhook 返回 202 但没有 PipelineRun**

EventListener 的 CEL 过滤失败。看 EventListener 日志里的 `filter` 结果，确认 `body.repository.name` 与触发器里的名字完全一致（区分大小写）。

**Gitea 容器里 clone 失败**

`ROOT_URL` 写的是外部域名，但 Tekton 在集群内用内部地址。检查 `ci/tekton/07-eventlistener.yaml` 里的 `repo-url`，不要依赖 DNS。

**Harbor push 报 `x509: certificate signed by unknown authority`**

节点 containerd 没信任 Harbor 的证书。按 [Harbor 章节](/platform/harbor) 把 CA 放到 `/etc/containerd/certs.d/harbor.home.arpa/ca.crt`，重启 containerd。

**镜像拉取失败 `401 Unauthorized`**

`harbor-pull` Secret 的 robot 密码过期或被轮换。重新跑 `platform/harbor/bootstrap.sh`，并确认 Deployment 的 `imagePullSecrets` 指向它。

## 进阶挑战

1. 把 `shop-deploy` 的写权限收窄到一个 deploy key，只允许 CI 推 `main`。
2. 给 Webhook 加 HMAC 校验：Gitea 支持 Secret，但 Tekton 的 CEL 没有 crypto 函数。写一个自定义 Interceptor，或用 Higress 的 key-auth 挡在前面。
3. 把「仓库 → 语言 / Dockerfile / 镜像名」的映射从 EventListener 里挪到 ConfigMap，减少新增服务时改 YAML 的次数。

## 小结

到这里，提交已经能变成事件，镜像仓库也有了最小权限的机器人账号。下一章把事件变成一条真正的流水线：先测试，再扫描，构建后立刻扫镜像，最后只把 SHA tag 写进部署仓库。
