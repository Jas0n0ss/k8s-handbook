# CI：从 Git push 到镜像进 Harbor

对应文章：[CI 流水线](/delivery/fullstack/ci)

## 前提

- Tekton Pipelines 与 Triggers 已安装（`tekton.dev/v1`、`triggers.tekton.dev/v1beta1`）
- Harbor 项目 `shop`、机器人账号 `robot$ci`（推送权限）
- Gitea 中的 `shop-deploy` 仓库与访问令牌（写权限）
- 节点能访问 Harbor，且 containerd 信任 Harbor 自签证书

## 安装

```bash
kubectl apply -k ci/tekton/
kubectl -n tekton-pipelines get tasks,pipelines
```

凭证由平台脚本自动写入：

- `platform/harbor/bootstrap.sh` → `ci-secrets` 的 Harbor 账密 + `harbor-push`
- `platform/gitea/bootstrap.sh` → `ci-secrets` 的 `git-token`
- `platform/sonar/bootstrap.sh` → `sonar-auth`

手工兜底可以复制示例并替换 `ChangeMe-*`：

```bash
cp ci/tekton/08-secrets.example.yaml /tmp/ci-secrets.yaml
# 编辑后
kubectl apply -f /tmp/ci-secrets.yaml
```

首次部署还需要初始镜像：

```bash
./scripts/bootstrap.sh images
```

## 手工触发一次

```bash
tkn pipeline start shop-ci -n tekton-pipelines \
  --param repo-url=http://gitea-http.gitea.svc.cluster.local:3000/shop/order-service.git \
  --param revision=main \
  --param service=order-service \
  --param language=java \
  --param image=harbor.home.arpa/shop/order-service \
  --param tag=manual-$(date +%s) \
  --param deploy-repo=http://gitea-http.gitea.svc.cluster.local:3000/shop/shop-deploy.git \
  --workspace name=source,volumeClaimTemplateFile=ci/tekton/workspace-template.yaml \
  --workspace name=dockerconfig,secret=harbor-push \
  --showlog
```

`workspace-template.yaml`：

```yaml
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 5Gi
```

## Gitea Webhook

仓库 → 设置 → Web 钩子 → 添加 `Gitea`：

- URL：`http://el-shop-listener.tekton-pipelines.svc.cluster.local:8080`
- 触发：推送事件
- 分支过滤：`main`

EventListener 在集群内以 ClusterIP 暴露，只有 Gitea 能访问；生产要再加 NetworkPolicy 和入口鉴权，见文章「安全边界」一节。

## 特权说明

`buildah-build-push` 需要在容器内 mount，因此以 `privileged` 运行。这是整条链路唯一的特权点：

- Tekton 命名空间单独隔离，NetworkPolicy 只放行 Harbor、Gitea、Sonar 和镜像源
- 构建节点使用独立节点池，跑完即回收
- 更严格的环境把构建移到集群外的 runner，集群内只做部署
