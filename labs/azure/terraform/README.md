# Terraform 管理 AKS：实验代码

本目录是 [用 Terraform 管理 AKS](https://k8s.404x.io/tech/terraform-aks) 的配套代码，创建一套可用于生产讨论的 AKS 基座：

| 文件 | 作用 |
| --- | --- |
| `versions.tf` | Terraform >= 1.9，azurerm `~> 5.0`，random 生成全局唯一后缀 |
| `providers.tf` | azurerm provider 与 `features`（资源组删除、Key Vault 软删除行为） |
| `variables.tf` | 区域、前缀、节点规格、CIDR、Workload Identity 的命名空间与 ServiceAccount |
| `main.tf` | 资源组、VNet/子网、Log Analytics、ACR、AKS、Key Vault、身份与角色分配 |
| `outputs.tf` | 集群名、资源组、ACR 登录服务器、OIDC issuer、Key Vault URI、kubeconfig 命令 |
| `backend.tf.example` | 远端 state 示例（Azure Storage + Entra ID 认证） |
| `terraform.tfvars.example` | 变量示例，subscription id 为占位符 |

## 验证状态

```text
Terraform v1.15.8
+ provider registry.terraform.io/hashicorp/azurerm v5.16.0
+ provider registry.terraform.io/hashicorp/random v3.9.1

terraform fmt -recursive      # 无输出，格式已统一
terraform init -backend=false # 成功
terraform validate            # Success! The configuration is valid.
```

以上只证明语法和 provider schema 正确；**没有在真实 Azure 订阅上执行 `plan`/`apply`**，也没有产生任何云端资源或费用。首次在真实订阅运行时，先用 `terraform plan` 逐项核对，尤其是区域可用区、VM 配额和 Kubernetes 版本。

## 创建的资源

| 资源 | 关键配置 |
| --- | --- |
| 资源组 | `<prefix>-rg` |
| VNet / 子网 | `10.20.0.0/16`，节点子网 `10.20.0.0/20` |
| Log Analytics | `PerGB2018`，保留 30 天，供 Container Insights 与控制面日志使用 |
| ACR | Premium、关闭 admin 用户、启用 data endpoint |
| AKS | Standard tier、SystemAssigned、3 可用区系统节点池、autoscaling 3–6、Azure Linux |
| AKS 网络 | Azure CNI Overlay + Cilium dataplane + Cilium network policy |
| AKS 身份 | OIDC issuer、Workload Identity、Entra RBAC |
| AKS 附加组件 | Key Vault Secrets Provider（2 分钟轮询）、oms_agent |
| Key Vault | RBAC 授权、软删除 7 天、开启 purge protection |
| 托管身份 | 业务 UAMI + federated credential，subject 为 `system:serviceaccount:<ns>:<sa>` |
| 角色分配 | kubelet identity → ACR 的 `AcrPull`；CSI 身份与业务 UAMI → Key Vault 的 `Key Vault Secrets User` |
| 诊断设置 | 可选，`category_group = "allLogs"` 发送到 Log Analytics |

## 前置条件

- Terraform >= 1.9，Azure CLI 已 `az login`，目标订阅已选对：`az account show`。
- 目标区域支持 3 个可用区和 `Standard_D4s_v5`：`az vm list-skus -l swedencentral --size Standard_D4s_v5 -o table`。
- 目标订阅有足够的 vCPU 配额（默认 3 台 4 vCPU，共 12 vCPU）。
- 注册所需 resource provider：

```bash
az provider register --namespace Microsoft.ContainerService
az provider register --namespace Microsoft.ContainerRegistry
az provider register --namespace Microsoft.KeyVault
az provider register --namespace Microsoft.OperationalInsights
az provider register --namespace Microsoft.ManagedIdentity
```

## 使用

```bash
cp terraform.tfvars.example terraform.tfvars
# 编辑 terraform.tfvars：至少替换 subscription_id 与全局唯一名称相关参数
terraform init
terraform fmt -recursive
terraform validate
terraform plan -out=tfplan
```

确认 plan 中的资源数量与命名后：

```bash
terraform apply tfplan
```

如果使用远端 state，先复制并填写 `backend.tf`，再执行 `terraform init -migrate-state`。示例后端使用 `use_azuread_auth = true`，当前身份需要存储账户上的 **Storage Blob Data Contributor**。

## 验证输出

```bash
terraform output
terraform output -raw kubeconfig_command
```

拿到 kubeconfig 后：

```bash
az aks get-credentials --resource-group "$(terraform output -raw resource_group_name)" \
  --name "$(terraform output -raw cluster_name)" --overwrite-existing
kubectl get nodes -o wide
az aks show -g "$(terraform output -raw resource_group_name)" \
  -n "$(terraform output -raw cluster_name)" \
  --query "{oidc:oidcIssuerProfile.issuerUrl, network:networkProfile, zones:agentPoolProfiles[0].availabilityZones}" -o yaml
```

## 与 azurerm 5.x 的对应关系

azurerm 5.x 对 AKS 资源做了参数重命名，本目录使用的是 5.x 名称，不要照抄旧教程里的 3.x/4.x 写法：

| 旧参数（3.x/4.x 常见） | 5.x 参数 |
| --- | --- |
| `automatic_channel_upgrade` | `automatic_upgrade_channel` |
| `node_os_channel_upgrade` | `node_os_upgrade_channel` |
| `default_node_pool.enable_auto_scaling` | `default_node_pool.auto_scaling_enabled` |
| `network_profile.network_dataplane` | `network_profile.network_data_plane` |
| `azurerm_federated_identity_credential` 的 `parent_id` | `user_assigned_identity_id` |
| `azurerm_key_vault` 的 `enable_rbac_authorization` | `rbac_authorization_enabled` |

另外，5.x 要求显式声明 `node_provisioning_profile`。这里用 `mode = "Manual"` 保留传统 Cluster Autoscaler；要改用 NAP（Node Auto Provisioning），把它改为 `mode = "Auto"` 并重新规划节点池策略。

## 设计取舍与已知边界

- **单系统节点池**：为了让代码聚焦网络与身份，业务负载暂时和系统组件共用节点池。生产环境应增加 `mode = "User"` 的节点池、加 taint，并把系统池设为 `only_critical_addons_enabled = true`。
- **API server 公网可达**：未启用 `private_cluster_enabled`，因为本地实验需要直接 `kubectl`。生产环境应改为私网集群并配合 Private DNS、跳板机或 Azure Bastion。
- **出口未收敛**：使用默认的 Standard Load Balancer 出站，没有 NAT Gateway / Azure Firewall / UDR。需要固定出口 IP 或强制流量检查时，另加 `nat_gateway_profile` 或防火墙子网。
- **ACR 公网**：未配置 Private Endpoint 和网络规则；生产可加 private link 并禁用公网访问。
- **入口与 GitOps 不在本目录**：App Routing、Gateway API、Istio、Argo CD 属于集群内 Day-1 配置，见 [AKS 生产化](https://k8s.404x.io/tech/aks) 与 `labs/azure/aks/`。
- **Entra RBAC 的集群访问**：代码开启了 `azure_rbac_enabled = true`，执行 `kubectl` 的用户还需要在集群上被授予 `Azure Kubernetes Service RBAC Cluster Admin`（或对应命名空间的 `Azure Kubernetes Service RBAC Writer`），否则 `az aks get-credentials` 之后仍然 403。本地实验可临时用 `--admin` 取管理员 kubeconfig，但不要把它交给 CI。
- **Defender、Azure Policy、维护窗口**：为控制实验成本未启用，生产基线见 AKS 文章的「安全基线」一节。
- **Kubernetes 版本**：默认 `1.36`（AKS 标准支持到 2027 年 6 月，2026 年 12 月时受支持的是 1.35、1.36、1.37），不代表当前区域一定支持。执行前用 `az aks get-versions -l <region> -o table` 确认，或把 `kubernetes_version` 设为 `null` 让 AKS 选择默认版本。

## 成本与销毁

保持这套资源运行的主要成本来自：3 台 `Standard_D4s_v5`（按需）、Standard LB、Premium ACR、Log Analytics 摄入量。实验结束立即销毁：

```bash
terraform destroy
```

注意：

- Key Vault 开启了 purge protection，销毁后名称仍被占用至软删除保留期结束；想复用名称需要换后缀或等待。
- ACR 和 Key Vault 名称含随机后缀，重复 `apply` 不会冲突。
- `prevent_deletion_if_contains_resources = false` 只适合实验；生产应改为 `true`，避免误删含资源的资源组。

## 常见失败

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `SkuNotAvailable` / 可用区不支持 | 区域没有该 VM 规格或可用区 | 换 `location` 或 `system_node_vm_size` |
| `QuotaExceeded` | 订阅 vCPU 配额不足 | 在门户提配额，或先减 `system_node_max` |
| `RoleAssignmentUpdateNotPermitted` | 当前身份没有 User Access Administrator/Owner | 换有权限的身份，或让管理员预建角色分配 |
| 角色分配 403 / `does not exist in the directory` | Entra 复制延迟 | 等 1–2 分钟重试；CI 中可加重试 |
| `KeyVaultNameNotAvailable` | 全局名称被占用 | 换 `prefix`，随机后缀会重新生成 |
| `CustomDNSNameNotInServiceCIDR` | `dns_service_ip` 不在 `service_cidr` 内 | 按变量说明调整 CIDR |
| `InvalidNetworkPluginMode` | 未同时设置 `network_plugin = "azure"` 与 overlay | 保持 `main.tf` 中的组合 |
