---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "GitHub Actions 基础、Docker、已完成「用 Terraform 管理 EKS」"
verified: false
---

# GitHub Actions 交付到 EKS

> 把 Access Key 存进 GitHub Secrets 是最常见、也最难收拾的做法：密钥不会过期，泄漏了也不知道是哪次运行用的。这一章用 OIDC 让 GitHub Actions 每次运行换一份 1 小时有效的 AWS 凭据，把 Terraform 的 plan/apply 和应用的构建、部署、冒烟串成两条流水线，审批卡在 apply 和部署之前。

::: info 本文清单
两条 workflow 位于 [`labs/aws/github-actions/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/aws/github-actions)，OIDC Provider 与部署角色由 [`labs/aws/terraform/github-oidc.tf`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/aws/terraform/github-oidc.tf) 创建。
:::

## 你将学到

- 配置 GitHub OIDC Provider 与 IAM 角色，用 `sub` 条件把角色限定到某个仓库的某个 environment。
- 把 Terraform 拆成 plan 与 apply 两个角色、两个 job，apply 只执行审批过的那份 plan。
- 用 Access Entry 把 CI 的集群权限限定在一个命名空间。
- 构建镜像推到 ECR，用 commit SHA 作为不可变 tag，部署后冒烟，失败自动回滚。

## 为什么需要它

[Azure DevOps 实战](azure-devops) 解决的问题在 GitHub 上同样存在：手工 apply 没有第二个人看 plan，执行环境不可复现，凭据散落在个人电脑上。GitHub Actions 的优势是和代码评审在同一个页面：PR 里能看到 plan 评论，合并后自动进入审批，审批人和代码评审人是同一批人。

另一个理由是凭据。OIDC 联合之后，仓库里只保存角色 ARN（不是秘密），真正的凭据每次运行现换、1 小时过期。即使 workflow 日志泄漏，也拿不到能长期使用的东西。

## 核心概念

### OIDC 信任链

```mermaid
%% title: GitHub Actions 换取 AWS 凭据
flowchart LR
  job["Actions job<br/>environment: production"]:::frontend
  gh["GitHub OIDC<br/>签发 JWT"]:::external
  sts["AWS STS<br/>校验 aud 与 sub"]:::security
  role["IAM 角色<br/>1 小时凭据"]:::cloud
  job -->|"请求 token"| gh
  gh -->|"JWT"| sts
  sts -->|"AssumeRoleWithWebIdentity"| role
```

job 声明 `permissions: id-token: write` 后，可以向 GitHub 申请一个 JWT。`aws-actions/configure-aws-credentials` 拿它调用 `AssumeRoleWithWebIdentity`，STS 按角色的信任策略校验两个字段：

| 字段 | 示例 | 作用 |
| --- | --- | --- |
| `aud` | `sts.amazonaws.com` | 确认 token 是发给 AWS 的 |
| `sub` | `repo:your-org/shop:environment:production` | 确认是哪个仓库、哪个 environment 或分支 |

`sub` 是安全边界。只写 `repo:your-org/shop:*` 意味着任何分支、任何 PR 的 workflow 都能扮演这个角色，包括别人 fork 后提交的 PR（取决于仓库设置）。本文的部署角色只接受 `environment:production`，而 production environment 在 GitHub 上配置了审批人和分支限制，审批就成了扮演角色的前提。

### 三个角色，三种权限

| 角色 | 谁用 | 权限 |
| --- | --- | --- |
| plan | PR 与 main 上的 plan job | 全局只读 + state 桶读写（写锁文件） |
| apply | main 上的 apply job，需要审批 | 创建与修改基础设施 |
| deploy | 应用部署 job，需要审批 | 推送一个 ECR 仓库 + `shop` 命名空间 Edit |

plan 角色也需要写 state 桶，因为 `use_lockfile` 要创建 `.tflock` 对象；但它不能改任何基础设施。apply 角色权限最大，它的信任策略应当只接受 `environment:production`。这两个角色管理整个账号的基础设施，属于账号引导（bootstrap）阶段的资源，不放在 EKS 这套代码里，避免「用 Terraform 修改正在执行 Terraform 的角色」。

deploy 角色由 `github-oidc.tf` 创建，IAM 权限只有推镜像和 `eks:DescribeCluster`，集群内权限通过 Access Entry 限定：

```hcl [github-oidc.tf]
resource "aws_eks_access_policy_association" "github_deploy" {
  cluster_name  = module.eks.cluster_name
  principal_arn = aws_iam_role.github_deploy[0].arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"

  access_scope {
    type       = "namespace"
    namespaces = ["shop"]
  }
}
```

这样即使部署 workflow 被篡改，也只能动 `shop` 命名空间，碰不到 `kube-system` 和其他团队的资源。

### plan 文件是审批对象

```yaml [terraform.yml]
apply:
  if: github.ref == 'refs/heads/main' && github.event_name == 'push'
  needs: plan
  environment: production
  steps:
    - uses: actions/download-artifact@v8
      with:
        name: tfplan
    - run: terraform init -input=false
    - run: terraform apply -input=false tfplan
```

apply job 下载 plan job 上传的 `tfplan`，而不是重新 plan。审批人看到的就是将要执行的。如果审批期间有人改了 state（比如另一次 apply），Terraform 会报 `Saved plan is stale` 并拒绝执行，这正是想要的行为。`concurrency` 设为不取消，避免第二次 push 把正在进行的 apply 中断。

### 镜像 tag 与回滚

ECR 仓库开了 `IMMUTABLE`，同一个 tag 不能覆盖。用 `github.sha` 作 tag，任何时候都能从集群里的镜像反查到 commit。回滚用 `kubectl rollout undo`，它回到上一个 ReplicaSet，也就是上一个 SHA，不需要重新构建。

## 动手实验

### 实验一：创建 OIDC Provider 与部署角色

**目标**：在 AWS 侧准备好 GitHub 能扮演的角色。

**环境**：已完成 [用 Terraform 管理 EKS](terraform-eks) 的实验三；有一个 GitHub 仓库（下文用 `your-org/shop`）。

在 `terraform.tfvars` 中设置：

```hcl [terraform.tfvars]
github_repository = "your-org/shop"
```

```bash
cd labs/aws/terraform
terraform plan -out=tfplan
terraform show tfplan | grep -E "will be created" | grep -E "github|access"
```

预期新增 5 个资源：OIDC Provider、IAM 角色、内联策略、Access Entry、Access Policy 关联。确认后：

```bash
terraform apply tfplan
terraform output -raw github_deploy_role_arn
```

一个账号只能有一个 `token.actions.githubusercontent.com` Provider。账号里已经有了（比如别的项目建过），apply 会报 `EntityAlreadyExists`，这时改成 `data "aws_iam_openid_connect_provider"` 引用现有的。

### 实验二：配置 GitHub 仓库

**目标**：仓库有 production environment、审批人和三个角色 ARN。

在仓库 **Settings → Environments** 新建 `production`：

- **Required reviewers**：至少一人，且勾选 **Prevent self-review**。
- **Deployment branches**：只允许 `main`。

在 **Settings → Secrets and variables → Actions** 添加：

| 名称 | 值 |
| --- | --- |
| `AWS_DEPLOY_ROLE_ARN` | 上一步输出的部署角色 ARN |
| `AWS_TF_PLAN_ROLE_ARN` | 账号引导阶段创建的 plan 角色 |
| `AWS_TF_APPLY_ROLE_ARN` | 账号引导阶段创建的 apply 角色 |

角色 ARN 不是秘密，放在 Secrets 里只是为了不在日志中显示账号 ID；也可以放在 Variables。

### 实验三：Terraform 流水线

**目标**：PR 上出现 plan 评论，合并后等待审批再 apply。

把 `terraform.yml` 复制到业务仓库的 `.github/workflows/`，把 `labs/aws/terraform` 的内容放到 `infra/aws/`，并按 [用 Terraform 管理 EKS](terraform-eks) 实验二配置好 `backend.tf`。

```bash
git checkout -b tf-add-tag
sed -i 's/ManagedBy   = "terraform"/ManagedBy   = "terraform"\n    Owner       = "platform"/' infra/aws/main.tf
git commit -am "infra: add Owner tag"
git push -u origin tf-add-tag
```

开 PR 后，plan job 会在 PR 下评论一段折叠的 plan，里面是若干 `~ update in-place`（`tags_all` 变化），没有 `must be replaced`。合并 PR，Actions 页面里 apply job 显示 **Waiting for review**，审批人点开能看到同一次运行的 plan 输出，批准后 apply 开始执行。

### 实验四：应用部署流水线

**目标**：push 到 main 后，镜像推到 ECR，`shop/web` 滚动到新版本，冒烟通过。

业务仓库的结构：

```text
shop/
├── app/              # Dockerfile 与源码
├── deploy/           # app.yaml、ingress-alb.yaml（来自 labs/aws/eks）
└── .github/workflows/deploy.yml
```

```bash
git commit --allow-empty -m "app: trigger deploy"
git push origin main
```

审批后 job 依次执行：

```text
✓ Configure AWS credentials      # OIDC 换取 deploy 角色
✓ amazon-ecr-login
✓ Build and push                 # <account>.dkr.ecr.us-west-2.amazonaws.com/shop-prod/web:<sha>
✓ Update kubeconfig
✓ Deploy                         # deployment "web" successfully rolled out
✓ Smoke test                     # smoke ok: k8s-shop-xxxx.us-west-2.elb.amazonaws.com
```

在本地确认集群里跑的就是这次 commit：

```bash
kubectl -n shop get deployment web -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

### 实验五：故障演练

**目标**：确认权限边界和自动回滚生效。

**越权**：在 `deploy.yml` 的 Deploy 步骤里加一行 `kubectl -n kube-system get secrets`，push 后这一步报：

```text
Error from server (Forbidden): secrets is forbidden: User "arn:aws:sts::111122223333:assumed-role/shop-prod-github-deploy/GitHubActions" cannot list resource "secrets" in API group "" in the namespace "kube-system"
```

**回滚**：把 Dockerfile 的启动命令改成一个不存在的二进制，push 后 `rollout status` 超时失败，`Roll back on failure` 步骤执行 `rollout undo`，Pod 回到上一个 SHA。因为 Deployment 的 `maxUnavailable` 默认 25% 且有 PDB，故障期间仍有旧副本在服务。

**审批绕过**：新建一个分支，把 `environment: production` 删掉后 push，`configure-aws-credentials` 报 `Not authorized to perform sts:AssumeRoleWithWebIdentity`，因为 token 的 `sub` 变成了 `repo:your-org/shop:ref:refs/heads/<branch>`，不匹配信任策略。

### 清理

```bash
cd labs/aws/terraform
terraform apply -var github_repository=""
```

`github_repository` 为空时 `count = 0`，OIDC Provider、角色和 Access Entry 会被删除。GitHub 侧删掉 environment 与 Secrets。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Could not load credentials from any providers` | job 缺 `id-token: write` 权限 | 在 workflow 或 job 级别加 `permissions` |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | `sub` 不匹配信任策略 | 用 `actions/github-script` 打印 token 的 `sub` 核对 |
| PR 上的 plan job 失败，`AccessDenied` 读 state | plan 角色没有 state 桶权限 | 给 plan 角色 state 桶的 `s3:GetObject`、`s3:PutObject`、`s3:DeleteObject`（锁文件） |
| apply 报 `Saved plan is stale` | 审批期间 state 被修改 | 重新运行整个 workflow，重新审批 |
| `kubectl` 报 `the server has asked for the client to provide credentials` | 部署角色没有 Access Entry | 核对 `aws eks list-access-entries` |
| 推镜像报 `tag invalid: The image tag already exists` | ECR 开了不可变 tag，重复运行同一个 SHA | 正常行为；重新部署用 `workflow_dispatch` 跳过构建 |

## 进阶挑战

1. 把 plan 评论换成只显示资源变更摘要（`terraform show -json` + `jq`），完整 plan 作为 artifact 下载。
2. 用 Argo CD 替换 Deploy 步骤：流水线只负责构建镜像和修改 GitOps 仓库里的 tag，集群自己拉取，对照 [GitOps](gitops) 一章。
3. 给部署 job 加 `cosign sign` 与 Kyverno 验签策略，只允许本流水线签过名的镜像进入 `shop` 命名空间。
4. 在私有 API 端点集群上运行这条流水线：用 Actions Runner Controller 在集群所在 VPC 里跑 self-hosted runner。

## 小结

GitHub Actions 交付到 EKS 的核心是三条边界：OIDC 的 `sub` 条件决定哪些 job 能拿到凭据，GitHub environment 的审批决定这些 job 什么时候能运行，Access Entry 的命名空间范围决定拿到凭据后能做什么。三条都配好，仓库里就没有长期密钥，任何一次部署都能追溯到一个 commit 和一位审批人。

## 延伸阅读

- [用 Terraform 管理 EKS](terraform-eks)：部署角色与 Access Entry 的完整代码。
- [EKS 生产化](eks)：被部署的示例应用与 ALB 入口。
- [Azure DevOps 实战](azure-devops)：同一条流水线在 Azure DevOps 上的写法。
- [CI/CD 流水线](../devops/ci-cd)：流水线分层与制品管理的通用原则。
- [Configuring OpenID Connect in Amazon Web Services](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services)：GitHub 官方的 OIDC 配置说明。
