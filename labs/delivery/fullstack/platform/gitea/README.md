# Gitea：代码仓库与 Webhook

对应文章：[代码仓库与 Webhook](/delivery/fullstack/repos)

## 安装

```bash
helm repo add gitea-charts https://dl.gitea.com/charts/
helm repo update
helm upgrade --install gitea gitea-charts/gitea -n gitea --create-namespace -f values.yaml
```

## 初始化

```bash
chmod +x bootstrap.sh
./bootstrap.sh
```

会创建 `shop` 组织下的四个服务仓库与 `shop-deploy`，把当前 `services/` 与 `gitops/shop-deploy` 推上去，并为每个服务仓库配置指向 Tekton EventListener 的 push webhook。

## 验证

```bash
curl -s http://gitea.home.arpa/api/v1/version
open http://gitea.home.arpa   # shopadmin / ChangeMe-Gitea
```

修改一次订单服务并提交，观察流水线自动创建：

```bash
kubectl -n tekton-pipelines get pipelineruns -w
```

## 换成 GitLab

关键差异只有三处：

| 能力 | Gitea | GitLab |
| --- | --- | --- |
| Webhook 头 | `X-Gitea-Event` | `X-Gitlab-Event` |
| 克隆地址 | `http://gitea-http.../shop/<repo>.git` | `http://gitlab.../shop/<repo>.git` |
| 流水线 | Tekton EventListener | `.gitlab-ci.yml`（[对照实现](../../ci/gitlab/.gitlab-ci.yml)） |

GitLab 的安装步骤见 [GitLab 平台部署](/delivery/gitlab)，把 `values.yaml` 里的存储类换成 Longhorn 即可。
