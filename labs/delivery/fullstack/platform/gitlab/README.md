# GitLab：代码仓库与 Webhook

对应文章：[代码仓库与 Webhook](/delivery/fullstack/repos)

## 安装

复用「GitLab 平台部署」章节的 Omnibus 清单（`labs/delivery/gitlab`），这里只把入口交给 Higress、去掉 SSH 的 LoadBalancer、数据卷改用 Longhorn：

```bash
kubectl apply -k .
kubectl -n gitlab rollout status statefulset/gitlab --timeout=20m
```

初始 root 密码在 `labs/delivery/gitlab/01-secret.yaml`，部署前修改。

## 初始化

```bash
./bootstrap.sh
```

脚本会：

1. 生成一个 7 天有效的 root 引导令牌；
2. 放行 webhook 访问集群内地址；
3. 创建 `shop` 组与四个服务仓库、`shop-deploy`，把 `services/` 与 `gitops/shop-deploy` 推上去；
4. 为每个服务仓库配置指向 Tekton EventListener 的 push webhook，令牌存进 `tekton-pipelines/gitlab-webhook`；
5. 给 `shop-deploy` 创建两个项目访问令牌：`tekton-ci`（写）写入 `ci-secrets/git-token`，`argocd`（只读）写入 Argo CD 仓库凭据。

## 验证

```bash
curl -s http://gitlab.home.arpa/-/readiness
open http://gitlab.home.arpa   # root / 01-secret.yaml 里的密码
```

修改一次订单服务并提交，观察流水线自动创建：

```bash
kubectl -n tekton-pipelines get pipelineruns -w
```

## 换成 Gitea 或 Forgejo

轻量的 Git 服务也能用，差异在三处：

| 能力 | GitLab | Gitea / Forgejo |
| --- | --- | --- |
| Webhook 校验 | Tekton `gitlab` 拦截器，比对 `X-Gitlab-Token` | `cel` 拦截器按 `X-Gitea-Event` 过滤，需另加签名校验 |
| 仓库名字段 | `body.project.path_with_namespace`（如 `shop/web`） | `body.repository.name` |
| 克隆地址 | `http://gitlab.gitlab.svc.cluster.local/shop/<repo>.git` | `http://<release>-http.<ns>.svc.cluster.local:3000/shop/<repo>.git` |
