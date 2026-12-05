---
level: "L4 · 实战"
difficulty: "进阶"
duration: "75 分钟"
prereq: "Terraform 基础、AKS 基本概念、Azure 订阅"
---

# 用 Terraform 管理 AKS

> 用门户建的集群，三个月后没人说得清某个参数是谁改的；用 Terraform 建的集群，`plan` 会把差异逐条列出来。这一章不重复 Terraform 语法，而是讲清楚 AKS 这类有状态、难重建的资源，state 该怎么放、模块怎么切、存量资源怎么 import、销毁时哪些坑不能踩。

::: info 本文清单
完整代码位于 [`labs/azure/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/azure/terraform)，已通过 `terraform fmt`、`terraform init -backend=false`、`terraform validate`，未在真实订阅 apply。
:::

## 你将学到

- 为 AKS 设计 state 后端：存储账户、容器、锁、Entra 认证与权限。
- 判断哪些东西该做成 module，哪些应该留在根目录。
- 读懂 AKS 的 plan：哪些字段是 in-place，哪些会强制重建。
- 把手工创建的 AKS 与 ACR import 进 state，并用 `refresh-only` 处理漂移。
- 用 workspace 或目录隔离环境。
- 在 CI 中生成可评论的 plan，控制密钥泄漏与销毁风险。

## 为什么需要它

AKS 的 Day-0 参数（网络插件、Pod CIDR、API Server 访问方式）大多 `ForceNew`。这意味着一次错误的 `terraform apply` 动的不只是配置，它会把集群删掉重建。Terraform 在这里的价值在于把「哪些变更会重建」提前暴露在 plan 里，让评审在变更发生前介入，而不只是少点几次门户。

另一个理由是权限：Terraform 会创建角色分配、托管身份、Key Vault 权限。散落在门户里很难审计，写成代码后可以用 `grep` 查「谁有 AcrPull」。代价是必须认真管理 state 与凭据，否则代码只是另一份会漂移的文档。

## 核心概念

### state 是事实来源

Terraform 用 state 把「代码里的资源」映射到「云端 ID」。AKS 的 state 里还有 kubeconfig、证书等敏感内容，所以 state 不能放本地、不能进 Git、不能公开读。推荐 Azure Storage 后端：

```hcl [backend.tf]
terraform {
  backend "azurerm" {
    resource_group_name  = "shop-tfstate-rg"
    storage_account_name = "shoptfstatexxxxx"
    container_name       = "tfstate"
    key                  = "azure/aks.tfstate"
    use_azuread_auth     = true
  }
}
```

`use_azuread_auth = true` 走 Entra 身份，不落存储账户密钥，代价是执行身份需要 `Storage Blob Data Contributor`。开启 blob 版本控制或软删除可在误删 state 时回滚。

### 模块结构

一个可维护的 AKS 仓库通常长这样：

```text
terraform/
├── modules/aks/            # AKS 及附加组件
├── modules/network/        # VNet、子网、NSG、Private DNS
└── envs/
    ├── prod/               # 根模块：组合 network + aks
    └── staging/
```

切模块的判据是「变更频率与权限边界」，不是「文件太长」：

- 网络与集群分开：网络与集群的审批人不同，state 也分开。
- 集群与 Day-1 附加组件分开：App Routing、Prometheus 可以用 Helm 管，也可以留在 Terraform 外；跨 module 只传 ID、名称、OIDC issuer 这类稳定输出。

### plan 与 apply

```bash
terraform init
terraform plan -out=tfplan
terraform show tfplan
```

审阅 plan 时按顺序看四件事：

1. **资源数量**：出现 `Plan: 0 to add, 12 to destroy` 先停下来。
2. **替换标记**：`-/+` 表示重建，AKS 的 `network_profile`、`name`、`resource_group_name` 变更都会触发。
3. **角色与后端**：`principal_id` 是否指向预期身份，plan 用的是不是目标环境的 state。

apply 用保存的 plan，而不是重新 plan：

```bash
terraform apply tfplan
```

在 CI 中尤其重要：审批看到的必须是最终执行的同一份变更。

### 漂移与 import

门户改动、手工 `az aks update`、其他工具写入都会造成漂移。先用 `terraform plan -refresh-only` 只读地看差异；确认后要么把代码改成云端现状，要么 `terraform apply -refresh-only` 接受现状（只更新 state，不改资源）。

存量集群用 import block（Terraform 1.5+）比 `terraform import` 更可复现：

```hcl
import {
  to = azurerm_kubernetes_cluster.this
  id = "/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.ContainerService/managedClusters/<name>"
}
```

```bash
terraform plan -generate-config-out=generated.tf
```

生成配置必须人工收敛：删掉默认值、补 `lifecycle`、把计算属性移到 `outputs`。不要直接接受生成文件。

### workspace 还是目录

| 方式 | 优点 | 缺点 |
| --- | --- | --- |
| workspace | 一套代码，`terraform workspace select prod` 切换 | state 隔离靠命名，容易在错误 workspace 执行 |
| 目录/根模块 | 环境边界清晰，CI 可按目录审批 | 代码重复，需要 module 收敛差异 |

环境少、差异小用 workspace；有独立审批、独立订阅或网络差异大时用目录。azurerm 后端会按 workspace 分 key 存储，但具体前缀由 `workspace_key_prefix` 决定，别假设路径。

```bash
terraform workspace new prod
terraform workspace select prod
terraform plan -var="prefix=shop-prod" -out=prod.tfplan
```

### 密钥与敏感数据

- 不要把 `terraform.tfvars`、state、plan 文件提交到 Git；`.gitignore` 至少覆盖 `.terraform/`、`*.tfstate*`、`*.tfplan`、`terraform.tfvars`。
- 标记 `sensitive = true` 只影响输出显示，不改变 state 明文存储的事实。
- CI 用 OIDC 联合身份，不用长期 client secret。
- AKS 的 kubeconfig 在 state 中，能读 state 就能进集群；state 存储账户要禁用公共访问、限制角色。

## 动手实验

### 实验一：本地校验与代码走读

**目标**：不连 Azure，先确认 provider schema 与变量默认值正确。

```bash
cd labs/azure/terraform
cp terraform.tfvars.example terraform.tfvars
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
```

预期输出：

```text
Success! The configuration is valid.
```

关键点：`versions.tf` 约束 azurerm `~> 5.0`；`main.tf` 用 `node_provisioning_profile { mode = "Manual" }` 保留 Cluster Autoscaler；`network_data_plane` 与 `network_policy` 必须同为 cilium。

### 实验二：配置 state 后端

**目标**：把本地 state 迁到 Azure Storage，并验证锁与权限。

```bash
export RG=shop-tfstate-rg
export SA=shoptfstate$RANDOM
az group create -n "$RG" -l swedencentral
az storage account create -n "$SA" -g "$RG" -l swedencentral \
  --sku Standard_ZRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false
az storage container create --account-name "$SA" -n tfstate --auth-mode login
```

复制 `backend.tf.example` 为 `backend.tf`，替换存储账户名，然后：

```bash
terraform init -migrate-state
terraform state list
```

`state list` 应列出已存在的资源。azurerm 后端用 blob lease 做锁，多人同时 apply 会报 `Error acquiring the state lock`。

### 实验三：plan 与 apply

**目标**：在真实订阅上创建资源前，读懂 plan 的每一类变更。

```bash
export ARM_SUBSCRIPTION_ID=<subscription-id>
terraform plan -out=tfplan
terraform show tfplan | head -80
```

重点看 `azurerm_kubernetes_cluster.this` 的 `network_profile` 是否 in-place、`acr_pull` 的 `principal_id` 是否来自 kubelet identity、Key Vault 的 RBAC 是否只创建一次。

确认后：

```bash
terraform apply tfplan
az aks get-credentials --resource-group "$(terraform output -raw resource_group_name)" \
  --name "$(terraform output -raw cluster_name)" --overwrite-existing
```

预期 `kubectl get nodes` 看到 3 个节点分布在 3 个可用区。若这里失败，先看 `az aks show --query agentPoolProfiles`，不要急着重跑 apply。

### 实验四：import 存量 AKS

**目标**：把门户创建的集群纳管，而不是删了重建。

```hcl
import {
  to = azurerm_kubernetes_cluster.this
  id = "/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.ContainerService/managedClusters/<name>"
}
```

```bash
terraform plan -generate-config-out=generated.tf
```

把 `generated.tf` 中与现有代码重复的部分合并，再跑一次 `terraform plan` 确认没有替换标记。

如果 plan 仍要替换集群，通常是网络参数无法从 import 还原（如 `pod_cidr`、`network_plugin_mode`）。不要强行 apply：先把真实值补进配置，或用 `lifecycle { ignore_changes = [...] }` 临时隔离，再安排重建窗口。

### 实验五：CI 中的 plan 评论

**目标**：让 PR 上的 plan 可读、可追溯，且不泄漏敏感值。

```yaml
- uses: azure/login@v2
  with:
    client-id: ${{ secrets.AZURE_CLIENT_ID }}
    tenant-id: ${{ secrets.AZURE_TENANT_ID }}
    subscription-id: ${{ secrets.AZURE_SUBSCRIPTION_ID }}
- run: |
    terraform init
    terraform plan -no-color -out=tfplan
    terraform show -no-color tfplan > plan.txt
- run: gh pr comment "$PR_NUMBER" --body-file plan.txt
  env:
    GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
```

`azure/login` 走 OIDC 时不需要 client secret，但 workflow 要有 `id-token: write` 权限。plan 文件作为 artifact 保存，apply 下载同一份文件；不要在新的 job 里重新 plan。

### 实验六：成本与销毁

**目标**：知道 `destroy` 会删什么、不会删什么，以及哪些资源会阻止重建。

```bash
terraform plan -destroy
terraform destroy
```

- Key Vault 开了 `purge_protection_enabled`，销毁后名称仍被占用到软删除期结束。
- ACR 里的镜像随仓库删除，但如果开了 geo-replication，副本需要单独确认。
- Log Analytics 工作区删除后日志不可恢复；需要留档就先导出。
- state 存储账户不由这套代码管理，销毁后单独删。

只暂停不销毁时用 `az aks stop`：节点计算费用停止，但磁盘、ACR、Log Analytics 仍计费。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Error acquiring the state lock` | 上一次 apply 中断或有人正在执行 | 确认无人运行后 `terraform force-unlock <lock-id>` |
| plan 要替换 AKS | 改了 `name`、`resource_group_name`、网络模式 | 停止 apply，评估重建窗口 |
| import 后 plan 仍要改一堆字段 | 生成配置包含默认值/计算属性 | 手工收敛，保留真实差异 |
| `terraform destroy` 卡在 Key Vault | purge protection / 软删除 | 接受保留期，或换名称重建 |

## 进阶挑战

1. 把根模块拆成 `network` 与 `aks` 两个 state，用 `terraform_remote_state` 或 Key Vault 传输出，比较耦合度。
2. 用 Terragrunt 或 Atmos 管理多环境，说明它解决了 workspace 的哪些问题。
3. 用 OPA/Conftest 在 CI 中禁止公网 API Server，并验证违规 plan 被拦截。

## 小结

Terraform 管理 AKS 的难点不在语法，而在三件事：state 放哪里、哪些变更会重建、存量资源怎么纳管。把这三件事定下来，代码本身反而简单。本文的代码通过了 `validate`，但**没有在真实订阅 apply**；plan 的具体输出取决于订阅、区域与配额，不要照抄文章里的资源数量。

对 AKS、Key Vault、ACR 这类难重建资源，永远先 `plan -out` 再 `show`，确认替换标记后再 apply。

## 延伸阅读

- [AKS 生产化](aks)：代码里每个参数的背景与验证方法。
- [Azure DevOps 实战](azure-devops)：把 plan/apply 放进带审批的流水线。
- [基础设施即代码：Terraform、Cluster API 与 Crossplane](../devops/iac)：Terraform 的通用概念与 GitOps 管理 IaC。
