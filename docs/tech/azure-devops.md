---
level: "L4 · 实战"
difficulty: "进阶"
duration: "70 分钟"
prereq: "Docker、Kubernetes、Terraform 基础"
---

# Azure DevOps 实战

> Azure DevOps 的价值不在「又一套 YAML」，而在服务连接、变量组、Environment 审批与自托管 agent 这几块企业能力。这一章把 Terraform 的 plan/apply、ACR 构建、AKS 部署和冒烟测试串成一条可审批的流水线，并说明哪些值必须外置、哪些权限不能省。

::: info 本文清单
完整流水线位于 [`labs/azure/devops/azure-pipelines.yml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/azure/devops/azure-pipelines.yml)，配套说明在同目录 `README.md`。流水线假设集群由 [`labs/azure/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/azure/terraform) 创建。
:::

## 你将学到

- 创建 ARM 与 ACR 两类服务连接，并优先使用工作负载身份联合而不是长期密钥。
- 用变量组管理环境参数，把 secret 放进 Key Vault 而不是 YAML。
- 配置 Environment 审批，让 apply 只在人工放行后执行。
- 把 Terraform state 放在 Azure Storage，并在流水线里正确传 plan。
- 用 `Docker@2` 推送 ACR、`KubernetesManifest@1` 部署 AKS、`kubectl` 做冒烟。

## 为什么需要它

手工执行 `terraform apply` 有两个问题：一是没有第二个人看到 plan，二是执行环境里的凭据、state、kubeconfig 无法复现。Azure DevOps 把这两件事变成流程：plan 作为 artifact 发布，apply 只能消费这份 artifact；服务连接把凭据收进平台，YAML 里只出现变量名。

另一个现实原因是网络：私网 AKS、ACR 防火墙、state 存储都可能只允许内网访问，自托管 agent 放在同一 VNet 或 peered VNet 里，比把集群暴露到公网简单。

## 核心概念

### 服务连接

服务连接是 Azure DevOps 保存 Azure 凭据的方式，流水线通过名称引用，不接触密钥本身：

| 类型 | 用途 | 认证建议 |
| --- | --- | --- |
| Azure Resource Manager | Terraform、`az aks get-credentials`、KubernetesManifest | 工作负载身份联合（自动或手动） |
| Azure Container Registry / Docker Registry | `Docker@2` 推送镜像 | ACR 的服务连接或 ACR 管理员凭据（不推荐后者） |

ARM 连接的身份至少需要：目标资源组 `Contributor`；因为 Terraform 会创建角色分配，还需要 `User Access Administrator` 或 `Owner`；state 存储账户上 `Storage Blob Data Contributor`；Entra RBAC 集群上 `Azure Kubernetes Service RBAC Writer`。

### 变量组与 Key Vault

变量组把「同一份 YAML 跑多个环境」变成可能。普通值（区域、资源组、集群名）放普通变量组；密钥、连接字符串放 Key Vault，再用变量组链接 Key Vault：

- 变量组只授权给需要的流水线，不要勾选「允许访问所有流水线」。
- Key Vault 链接的变量在运行时才取，不会出现在 YAML 或日志里。
- `$(var)` 是编译/运行时宏替换；secret 变量不会自动解密到脚本环境，需要显式映射成环境变量。

### Environment 审批

`environment: aks-prod` 不只是一个名字，它绑定了审批人、检查项和部署历史。把 Apply 放进 deployment job 并绑定 environment 后，流水线会停在审批点，审批人能看到这次运行的 plan artifact 再放行。

审批应加在 **Apply 之前**，而不是之后。Build/Deploy 也建议加「分支限制」与「Exclusive lock」，避免两个发布同时改同一个集群。

### 自托管 agent

托管 agent 适合 Validate/Plan，但涉及私网 AKS、ACR 或 state 防火墙时，需要自托管池。机器上要有 Docker daemon、Azure CLI、kubectl、Terraform 与 curl；不要持久化 kubeconfig，每次 `az aks get-credentials` 覆盖。多个 job 并发时给每个 agent 独立工作目录，避免 Terraform 插件缓存互相污染。

### 流水线阶段

```text
Validate → Plan → Apply（environment 审批）→ Build（ACR）→ Deploy（AKS）→ Smoke
```

Validate 与 Plan 在 PR 上也跑；Apply 之后的所有阶段用条件排除 `PullRequest`，避免 PR 触发真实变更。

### 与 GitHub Actions、Tekton 对比

| 维度 | Azure DevOps | GitHub Actions | Tekton |
| --- | --- | --- | --- |
| 托管方式 | SaaS + 自托管 agent | SaaS + self-hosted runner | 完全自托管在 K8s |
| 审批 | Environments + Approvals/Checks | Environments + required reviewers | 需自建 ApprovalTask |
| Azure 集成 | 服务连接、变量组、Key Vault 一等公民 | OIDC + azure/login，需自己拼 | 全部自己写 Task |
| 生态 | Marketplace 扩展 | Marketplace Action | Tekton Hub，较少 |
| 适合 | 企业已在 ADO、需要内网 agent | 代码在 GitHub、评审同屏 | 平台团队要完全可控、可复现 |

选型顺序：代码在哪、合规要求什么、团队有没有平台人力。三者都满足时再谈喜好。

## 动手实验

**环境**：Azure 订阅、Azure DevOps 组织与项目、一个自托管 agent 池；Terraform state 存储已按 [用 Terraform 管理 AKS](terraform-aks) 创建。

### 实验一：创建服务连接

**目标**：让流水线在不保存密钥的情况下操作订阅。

在 **Project settings → Service connections → New service connection** 创建：

1. `sc-shop-azure`：Azure Resource Manager，选择订阅，认证方式选 Workload identity federation（Automatic）。
2. `sc-shop-acr`：Azure Container Registry，指向目标 ACR。

确认连接可用：

```bash
az devops service-endpoint list \
  --org "https://dev.azure.com/<org>" \
  --project "<project>" -o table
```

首次保存时 Azure DevOps 会在 Entra 里创建应用与 federated credential；如果企业策略禁止自动创建，改用手动方式，把 issuer/subject 填进应用注册。

### 实验二：变量组与 Key Vault

**目标**：把环境参数集中管理，secret 不进 YAML。

```bash
az pipelines variable-group create \
  --name shop-aks-common \
  --org "https://dev.azure.com/<org>" \
  --project "<project>" \
  --variables \
    selfHostedPool=aks-selfhosted \
    terraformVersion=1.9.8 \
    azureServiceConnection=sc-shop-azure \
    acrServiceConnection=sc-shop-acr \
    subscriptionId=00000000-0000-0000-0000-000000000000 \
    tfStateResourceGroup=shop-tfstate-rg \
    tfStateStorageAccount=shoptfstatexxxxx \
    tfStateContainer=tfstate \
    aksResourceGroup=shop-rg \
    aksClusterName=shop-aks \
    acrLoginServer=shopacrxxxxx.azurecr.io
```

再建一个 `shop-aks-secrets`，在 Library 里勾选 **Link secrets from an Azure key vault as variables**，授权 Key Vault 读取。流水线顶部用 `- group:` 引用两个组：

```yaml
variables:
  - group: shop-aks-common
  - group: shop-aks-secrets
  - name: tfDir
    value: labs/azure/terraform
```

### 实验三：配置 Environment 审批

**目标**：apply 之前必须有人看过 plan。

1. **Pipelines → Environments → New environment**，命名 `aks-prod`。
2. **Approvals and checks → Approvals**，加入至少两名审批人。
3. 需要时加 **Exclusive lock** 与 **Business hours**。
4. 在流水线权限里确认 `aks-prod` 已授权，否则会报 environment not found。

YAML 侧只需要：

```yaml
- deployment: terraform_apply
  environment: aks-prod
  strategy:
    runOnce:
      deploy:
        steps:
          - download: current
            artifact: tfplan
```

### 实验四：Terraform state 与 plan

**目标**：让 plan 在 CI 里可复现，并把结果留给审批。

```yaml
- task: AzureCLI@2
  inputs:
    azureSubscription: $(azureServiceConnection)
    addSpnToEnvironment: true
    scriptType: bash
    scriptLocation: inlineScript
    inlineScript: |
      set -euo pipefail
      export ARM_CLIENT_ID="$servicePrincipalId"
      export ARM_TENANT_ID="$tenantId"
      export ARM_SUBSCRIPTION_ID="$(subscriptionId)"
      if [ -n "${servicePrincipalKey:-}" ]; then
        export ARM_CLIENT_SECRET="$servicePrincipalKey"
      else
        export ARM_USE_OIDC=true
        export ARM_OIDC_TOKEN="$idToken"
      fi
      terraform -chdir="$(tfDir)" init -input=false \
        -backend-config="resource_group_name=$(tfStateResourceGroup)" \
        -backend-config="storage_account_name=$(tfStateStorageAccount)" \
        -backend-config="container_name=$(tfStateContainer)" \
        -backend-config="key=$(tfStateKey)" \
        -backend-config="use_azuread_auth=true"
      terraform -chdir="$(tfDir)" plan -input=false -out=tfplan
```

`addSpnToEnvironment: true` 在有 secret 的连接下注入 `servicePrincipalKey`，在 WIF 连接下注入 `idToken`；上面的分支两种都兼容。plan 文件用 `publish` 发布，apply 阶段 `download` 同一份，不重新 plan。

### 实验五：构建并推送 ACR

**目标**：产出带 `BuildId` 标签的镜像，tag 可追溯到提交。

```yaml
- task: Docker@2
  inputs:
    command: buildAndPush
    containerRegistry: $(acrServiceConnection)
    repository: shop/web
    dockerfile: $(appDir)/Dockerfile
    buildContext: $(appDir)
    tags: |
      $(Build.BuildId)
```

ACR 关闭 admin 用户后，`Docker@2` 依赖服务连接里的 ACR 凭据。不要把 `az acr login` 的密码写进脚本；临时登录只在本地调试时用。

### 实验六：部署 AKS 与冒烟

**目标**：通过 ARM 连接部署，不落 kubeconfig；用 rollout 与 HTTP 探活证明成功。

```yaml
- task: KubernetesManifest@1
  inputs:
    action: deploy
    connectionType: azureResourceManager
    azureSubscriptionConnection: $(azureServiceConnection)
    azureResourceGroup: $(aksResourceGroup)
    kubernetesCluster: $(aksClusterName)
    namespace: $(namespace)
    containers: |
      $(acrLoginServer)/shop/web:$(Build.BuildId)
    manifests: |
      # 完整 Deployment + Service 见 azure-pipelines.yml；containers 替换镜像 tag
```

冒烟阶段用 `kubectl`：

```bash
az aks get-credentials -g "$(aksResourceGroup)" -n "$(aksClusterName)" --overwrite-existing
kubectl -n "$(namespace)" rollout status deployment/shop-web --timeout=180s
kubectl -n "$(namespace)" port-forward svc/shop-web 18080:80 &
sleep 5
curl -fsS http://127.0.0.1:18080/healthz
```

`rollout status` 失败时先看 `kubectl describe pod` 与 `kubectl logs`；`curl` 失败但 Pod Ready，通常是 Service selector、端口或 NetworkPolicy 的问题。

### 实验七：运行与审批

**目标**：走完一次完整发布，并确认审批记录可追溯。

```bash
az pipelines runs list --org "https://dev.azure.com/<org>" \
  --project "<project>" --top 5 -o table
```

在运行详情里应看到：Plan 阶段发布了 `tfplan`，Apply 停在 `aks-prod` 审批点，批准后 Build 与 Deploy 依次执行。任何一步失败都保留 artifact 与日志，不要靠重跑整条流水线绕过审批。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Could not resolve service connection` | 名称拼错或未授权给流水线 | 查变量组值，Project settings 里授权 |
| WIF 连接下 Terraform 报凭据错误 | 仍在使用 `ARM_CLIENT_SECRET` | 改用 `ARM_USE_OIDC` + `ARM_OIDC_TOKEN` |
| Apply 卡在审批 | environment 未授权或审批人离职 | 检查 environment 权限与审批组 |
| `Error acquiring the state lock` | 上一次运行中断 | 确认无运行后 `terraform force-unlock` |
| 私网集群 `dial tcp timeout` | agent 不在 VNet | 换自托管池或 peered VNet |

## 进阶挑战

1. 把 Validate/Plan 放到托管 agent，Apply 与 Deploy 放到 VNet 内自托管池，验证网络与成本的取舍。
2. 用模板强制所有流水线引用 `shop-aks-common`，禁止在 YAML 里硬编码订阅。
3. 给 Deploy 加 `HelmDeploy@0` 分支，比较 KubernetesManifest 与 Helm 的回滚行为。
4. 用 Azure Monitor 或流水线审计日志，统计每次发布的审批人、plan 链接与镜像 digest。

## 小结

Azure DevOps 把「谁能改生产」拆成四层：服务连接控制凭据，变量组控制参数，Environment 控制审批，agent 池控制网络位置。四层都配好，YAML 本身反而很短。

流水线 YAML 已通过解析，Terraform 代码已通过 `validate`；两者都**没有在真实 Azure DevOps 组织里跑过一次完整发布**，命令与任务输入以当前 Azure CLI、Azure Pipelines 文档为准。真正上线前，先用一个空资源组和一个测试集群跑通审批链，再换生产。

## 延伸阅读

- [用 Terraform 管理 AKS](terraform-aks)：state 后端与 plan/apply 的细节。
- [AKS 生产化](aks)：部署目标集群的基线。
- [CI/CD 流水线](../devops/ci-cd)：与 GitLab CI、Jenkins 的横向对比。
- [GitOps](gitops)：如果选择 Argo CD 而不是流水线直推。
