# Azure DevOps：Terraform + ACR + AKS 流水线

本目录是 [Azure DevOps 实战](https://k8s.404x.io/tech/azure-devops) 的配套流水线。`azure-pipelines.yml` 覆盖六个阶段：

```text
Validate (fmt/validate) -> Plan -> Apply (environment 审批)
      -> Build (Docker build/push ACR) -> Deploy (KubernetesManifest) -> Smoke
```

Validate 与 Plan 在 PR 上也会跑；Apply 之后的所有阶段都用条件排除 `PullRequest`，避免 PR 触发真实变更。

## 一次性准备

### 1. Terraform state 存储

```bash
export RG=shop-tfstate-rg
export SA=shoptfstate$RANDOM
export SUB=$(az account show --query id -o tsv)

az group create -n "$RG" -l swedencentral
az storage account create -n "$SA" -g "$RG" -l swedencentral \
  --sku Standard_ZRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false
az storage container create --account-name "$SA" -n tfstate --auth-mode login
```

服务连接对应的身份需要在该存储账户上具备 **Storage Blob Data Contributor**（后端使用 `use_azuread_auth = true`，不落存储密钥）：

```bash
export SA_ID=$(az storage account show -g "$RG" -n "$SA" --query id -o tsv)
az role assignment create --assignee <服务连接身份 objectId> \
  --role "Storage Blob Data Contributor" --scope "$SA_ID"
```

### 2. 服务连接

在 **Project settings → Service connections** 创建两个连接：

| 名称（变量组中的值） | 类型 | 用途 |
| --- | --- | --- |
| `sc-shop-azure` | Azure Resource Manager | Terraform、`az aks get-credentials`、KubernetesManifest |
| `sc-shop-acr` | Azure Container Registry / Docker Registry | Docker@2 推送镜像 |

ARM 连接优先选 **Workload identity federation（工作负载身份联合）**，不要选长期 client secret。流水线里的 `AzureCLI@2` 已经同时兼容两种方式：有 `$servicePrincipalKey` 时用 secret，没有时用 `$idToken` + `ARM_USE_OIDC=true`。

该身份至少需要：

- 目标资源组上的 **Contributor**（创建 AKS、VNet、ACR、Key Vault 等）。
- **User Access Administrator** 或 **Owner**：Terraform 会创建 AcrPull / Key Vault Secrets User 角色分配。
- state 存储账户上的 **Storage Blob Data Contributor**。
- 若 AKS 开启了 Entra RBAC，还需要集群上的 **Azure Kubernetes Service RBAC Writer** 才能部署工作负载。

### 3. 变量组

创建变量组 `shop-aks-common`（不要勾选“允许访问所有流水线”，只授权给本流水线）：

| 变量 | 示例 | 说明 |
| --- | --- | --- |
| `selfHostedPool` | `aks-selfhosted` | 自托管 agent 池名称 |
| `terraformVersion` | `1.9.8` | TerraformInstaller 安装的版本 |
| `azureServiceConnection` | `sc-shop-azure` | ARM 服务连接名 |
| `acrServiceConnection` | `sc-shop-acr` | ACR 服务连接名 |
| `subscriptionId` | `00000000-0000-0000-0000-000000000000` | 占位符，换成真实订阅 |
| `tfStateResourceGroup` | `shop-tfstate-rg` | state 资源组 |
| `tfStateStorageAccount` | `shoptfstatexxxxx` | state 存储账户 |
| `tfStateContainer` | `tfstate` | state 容器 |
| `aksResourceGroup` | `shop-rg` | AKS 所在资源组 |
| `aksClusterName` | `shop-aks` | 集群名 |
| `acrLoginServer` | `shopacrxxxxx.azurecr.io` | ACR 登录服务器 |

需要保密的值放另一个变量组 `shop-aks-secrets`，用 **Library → Variable group → Link secrets from an Azure key vault** 链接 Key Vault。本流水线只引用 `$(...)`，不会把 secret 写进 YAML 或日志。

### 4. Environment 与审批

1. **Pipelines → Environments → New environment**，命名 `aks-prod`（与 YAML 中的 `environment:` 一致）。
2. 打开环境 → **Approvals and checks** → **Approvals**，加入审批人。
3. 需要更严格时再加 **Exclusive lock**（同一时间只允许一个部署）和 **Business hours**。
4. 在流水线权限里确认 `aks-prod` 允许本流水线使用，否则 Apply 会卡在 “environment not found / not authorized”。

审批发生在 **Apply 之前**，审批对象是已经发布为 artifact 的 `tfplan`；Apply 阶段不会重新 plan。

### 5. 自托管 agent

托管池（`ubuntu-latest`）也能跑，但需要能访问 AKS API Server、ACR 和 state 存储。自托管池的机器需要预装：

- Docker daemon（Docker@2 构建）
- Terraform（TerraformInstaller 也会装，预装可省时间）
- Azure CLI、`kubectl`、`curl`
- 出站访问 `*.azurecr.io`、AKS API Server、`*.blob.core.windows.net`

不要把 kubeconfig 持久化到 agent；流水线里每次 `az aks get-credentials` 覆盖写入。多个 job 并发时给 agent 独立的工作目录，避免 Terraform 插件缓存互相干扰。

## 首次运行

```bash
az pipelines create \
  --name shop-aks \
  --repository k8s-handbook \
  --repository-type github \
  --branch main \
  --yml-path labs/azure/devops/azure-pipelines.yml \
  --service-connection <GitHub 服务连接名>
```

如果 state 容器里还没有 state，第一次 Apply 会创建全部资源；如果资源是手工建的，先按 Terraform 文章的 `import` 流程纳管，再跑流水线，否则 Plan 会尝试重建。

## 阶段说明与替换点

| 阶段 | 关键任务 | 失败时先看 |
| --- | --- | --- |
| Validate | `TerraformInstaller@1`、`terraform fmt -check`、`init -backend=false`、`validate` | 格式、provider 版本、变量默认值 |
| Plan | `AzureCLI@2` + `terraform plan -out=tfplan` | 服务连接权限、state 锁、配额 |
| Apply | deployment job + `environment: aks-prod` | 审批是否通过、plan 是否过期 |
| Build | `Docker@2 buildAndPush` | ACR 服务连接、Dockerfile 路径 |
| Deploy | `KubernetesManifest@1` | ARM 连接对集群的 RBAC、namespace 是否存在 |
| Smoke | `kubectl rollout status` + `port-forward` + `curl` | Pod 是否 Ready、Service 端口、NetworkPolicy |

`KubernetesManifest@1` 通过 ARM 连接直接操作集群，不需要 kubeconfig。若改用 Helm：

```yaml
- task: HelmDeploy@0
  inputs:
    connectionType: azureResourceManager
    azureSubscriptionConnection: $(azureServiceConnection)
    azureResourceGroup: $(aksResourceGroup)
    kubernetesCluster: $(aksClusterName)
    namespace: $(namespace)
    command: upgrade
    chartType: FilePath
    chartPath: deploy/helm/shop-web
    releaseName: $(releaseName)
    valueFile: deploy/helm/shop-web/values-prod.yaml
    arguments: --set image.repository=$(acrLoginServer)/$(imageRepository) --set image.tag=$(Build.BuildId)
```

## 安全与运维注意

- 变量组只授权给需要的流水线；secret 变量不要在脚本里 `echo`。
- Apply 只接受 Plan 产出的 artifact，禁止在 Apply 阶段重新 `terraform plan`。
- 生产环境用 **分支保护 + environment 审批 + 必需模板**；`main` 不允许直接推送。
- 流水线身份遵循最小权限：实验可给资源组 Contributor，生产建议拆成“网络/集群/应用”三个身份。
- 定期清理旧 artifact 和 ACR 中不再部署的镜像，控制存储成本。

## 清理

```bash
# 先销毁 Terraform 管理的资源（state 存储账户保留，便于审计）
cd labs/azure/terraform
terraform destroy

# 确认无资源后删除 state 存储账户
az storage account delete -g shop-tfstate-rg -n <storage-account> --yes
az group delete -n shop-tfstate-rg --yes --no-wait
```
