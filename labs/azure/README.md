# Azure 实验：依赖与顺序

本目录对应「Azure 与 Terraform」模块的三篇文章。三套内容有依赖关系，建议按下面的顺序做：

```text
terraform/  ──创建──> AKS 集群 + ACR + Key Vault + 身份
   │                         │
   │                         ├──> aks/  ──Day-1──> Workload Identity、CSI、入口、观测、升级
   │                         │
   └──state/服务连接──────────┴──> devops/ ──CI/CD──> Plan/Apply、构建推送、部署、冒烟
```

| 顺序 | 目录 | 依赖 | 产出 | 参考文章 |
| --- | --- | --- | --- | --- |
| 1 | [`terraform/`](terraform/) | Azure 订阅、Terraform >= 1.9、az login | VNet、AKS、ACR、Key Vault、Log Analytics、角色分配 | [用 Terraform 管理 AKS](https://k8s.404x.io/tech/terraform-aks) |
| 2 | [`aks/`](aks/) | 第 1 步的集群输出 | Workload Identity、SecretProviderClass、Ingress、监控验证、升级演练 | [AKS 生产化](https://k8s.404x.io/tech/aks) |
| 3 | [`devops/`](devops/) | 第 1 步的 state 与资源、第 2 步的集群 RBAC | Validate → Plan → Apply → Build → Deploy → Smoke 流水线 | [Azure DevOps 实战](https://k8s.404x.io/tech/azure-devops) |

## 最小依赖清单

1. **订阅与权限**：实验建议用独立订阅或独立资源组。Terraform 会创建角色分配，执行身份至少需要资源组上的 `Contributor` + `User Access Administrator`（或 `Owner`）。
2. **配额**：默认 3 台 `Standard_D4s_v5`（12 vCPU）+ 可能的升级 surge。先查配额：`az vm list-usage -l swedencentral -o table`。
3. **版本**：Terraform >= 1.9（azurerm 5.x），Azure CLI >= 2.60，`kubectl` 与集群版本相差不超过一个小版本。
4. **state**：第 3 步需要 Azure Storage 容器；第 1 步本地实验可以先用本地 state，再迁移。
5. **应用**：第 3 步的 Build 阶段复用 `labs/delivery/fullstack/services/web` 作为示例应用；Deploy 的清单内联在流水线里。

## 建议节奏

| 步骤 | 时间 | 检查点 |
| --- | --- | --- |
| `terraform init/fmt/validate/plan` | 20 分钟 | plan 中没有意外重建，CIDR 不重叠 |
| `terraform apply` | 15–25 分钟 | AKS 创建完成，`kubectl get nodes` 三个可用区各一台 |
| Workload Identity + CSI | 20 分钟 | Pod 内出现 `AZURE_FEDERATED_TOKEN_FILE`，Secret 同步成功 |
| 入口与观测 | 20 分钟 | Ingress 有地址，Log Analytics 能查到 `KubePodInventory` |
| 升级演练 | 15 分钟 | PDB 审计通过，节点池 surge 升级完成 |
| 流水线 | 30 分钟 | 审批后 Apply 成功，镜像 tag 可在 AKS 中追溯 |

## 成本控制

- 实验结束先 `terraform destroy`，再删除 state 存储账户和资源组。
- 不需要 24 小时运行时，用 `az aks stop -g <rg> -n <cluster>` 停控制面与节点，`az aks start` 恢复；停机期间不产生节点计算费用，但磁盘、ACR、Log Analytics 仍计费。
- ACR 用 Premium 是为了 private link 与 data endpoint；纯实验可把 `sku` 改成 `Basic`，但不要在生产这样省。
- Log Analytics 按摄入量计费，实验完把保留天数调低或删除工作区。

## 清理顺序

```bash
# 1. 删除集群内的实验对象（Ingress、SecretProviderClass、federated credential）
# 2. 销毁 Terraform 管理的资源
cd terraform && terraform destroy

# 3. 确认资源组为空后删除
az group delete -n shop-rg --yes --no-wait
```

Key Vault 有 purge protection，删除后名称会保留到软删除期结束；不要反复用同一名称重建。

## 说明

三篇文章中的命令与 YAML 已按 azurerm 5.x / Azure CLI 2.88 校对，Terraform 代码通过了 `terraform validate`，但**没有在真实订阅上执行 apply**，因此不提供虚构的部署输出。涉及订阅 ID、租户 ID、对象 ID 的地方一律使用占位符。
