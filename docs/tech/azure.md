---
level: "L5 · 参考"
difficulty: "全阶段"
duration: "30 分钟"
prereq: "无"
---

# Azure 与 Terraform

> Azure 在 Kubernetes 场景里的差异不在「有没有托管集群」，而在几项默认能力：Entra ID 贯穿控制面与工作负载、ACR 与 Key Vault 原生集成、Azure CNI 与 Cilium 的数据面选择、以及 Terraform provider 对资源生命周期的覆盖程度。这个模块用三篇文章把这些差异落到可执行的代码与流水线上。

```mermaid
%% title: 模块学习路径
flowchart LR
  tf["Terraform 基座<br/>网络 · AKS · ACR · 身份"]:::cloud
  aks["AKS 生产化<br/>入口 · 密钥 · 观测 · 升级"]:::backend
  ado["Azure DevOps<br/>Plan · 审批 · 部署"]:::frontend
  tf -->|"输出集群"| aks
  tf -->|"state 与资源"| ado
  aks -->|"部署目标"| ado
```

## 你将学到

- 判断什么时候用 AKS、什么时候自建，以及 AKS Automatic 与 Standard 的边界。
- 用 Terraform（azurerm 5.x）创建一套带 3 可用区、Overlay 网络、Cilium、Workload Identity 的 AKS 基座。
- 在 AKS 上启用 Key Vault CSI、入口、Managed Prometheus，并做升级与 PDB 检查。
- 用 Azure DevOps 串起 Terraform 审批、ACR 构建、KubernetesManifest 部署与冒烟测试。
- 在 Terraform 与 Bicep、Azure DevOps 与 GitHub Actions 之间做出有理由的选择。

## 为什么需要它

很多团队上 Azure 的路径是「门户点一个 AKS，能跑 Pod 就算完成」。真正的事故往往发生在 Day-0 决定上：Pod 网段规划错了只能重建集群，API Server 公网暴露后补私网要迁移，kubelet 身份没有 AcrPull 就整批 ImagePullBackOff，Workload Identity 少了 OIDC issuer 就得重建。先读安装文档再补配置，返工成本远高于一开始选对。

这个模块不重复讲 Kubernetes 基础，也不重复讲 Terraform 语法。它假设你已经会写 Pod、Service、Ingress，知道 `terraform plan` 是什么，然后把 Azure 特有的决策点、生产默认值和一条完整交付链路摊开。

## 核心概念

### 托管控制面与节点

AKS 的控制面由 Azure 管理，节点池在你的订阅里。控制面本身不计费（Free tier），Standard tier 收费但提供 99.95% 的 API Server SLA 和可用区冗余。节点池才是主要成本来源，也是你唯一需要关心补丁与升级节奏的部分。

### 身份是主线

Azure 上的权限模型有三层，混在一起最容易出错：

| 层 | 作用 | 典型对象 |
| --- | --- | --- |
| Entra ID + Azure RBAC | 谁能操作 Azure 资源、谁能访问集群 API | 用户、组、服务主体、托管身份 |
| Kubernetes RBAC | 集群内谁能读写哪些资源 | Role/ClusterRole、ServiceAccount |
| 工作负载身份 | Pod 以什么身份访问 Key Vault、Storage、SQL | UAMI + federated credential |

AKS 的 kubelet 身份用于拉镜像、挂盘；CSI 驱动有独立身份；业务 Pod 通过 Workload Identity 拿短期 token。三套身份不要共用。

### 网络是 Day-0

AKS 支持 kubenet、Azure CNI（VNet 可路由）、Azure CNI Overlay，数据面可选 Azure 或 Cilium。网络插件、Pod CIDR、Service CIDR、API Server 访问方式创建后基本不能改。模块默认选择 **Azure CNI Overlay + Cilium**：Pod IP 不消耗 VNet 地址，NetworkPolicy 由 eBPF 执行，规模上限和地址规划都更从容。

### 代码与流水线

Terraform 负责「资源存在且配置正确」，Azure DevOps 负责「变更经过评审后按顺序执行」。两者之间的契约是 state 与 plan 文件：流水线不能绕过 state 手工改资源，也不能重新 plan 后再 apply 一份未经审批的变更。

## 选型边界

这三组选择决定了后面所有代码的形状，先给结论再看理由。

### AKS 还是自建

| 维度 | AKS | 自建（kubeadm / RKE2 / Talos） |
| --- | --- | --- |
| 控制面 | Azure 负责 etcd、API Server、补丁与 SLA | 自己负责升级、备份、证书与高可用 |
| 成本结构 | 控制面 Free/Standard tier + 节点 + 托管服务 | 控制面节点 + 人力 + 可观测性栈 |
| 网络 | CNI、数据面、负载均衡有托管选项，定制受限于产品边界 | 完全自由，可上任何 CNI/SRv6/多网卡方案 |
| 身份 | Entra ID、Workload Identity、Azure RBAC 原生 | 自建 OIDC、LDAP、证书体系 |
| 升级 | 自动通道、维护窗口、节点镜像编排 | 全权控制，也全部自己验证 |
| 可移植性 | 中，API 兼容但网络/身份/存储有云绑定 | 高，适合多云与离线环境 |
| 适合 | 团队小、需要 SLA、合规允许托管 | 特殊网络、强隔离、离线、平台团队成熟 |

判断顺序：先看合规是否允许托管控制面，再看网络是否需要 AKS 不支持的能力，最后算「控制面省下的人力是否大于托管绑定成本」。仅为省几台控制面机器而选自建，通常不划算。

### Terraform 还是 Bicep

| 维度 | Terraform / OpenTofu | Bicep |
| --- | --- | --- |
| 状态 | 有 state，需要后端、锁与迁移策略 | 无状态，按 ARM 部署 |
| 范围 | 多云，Azure 只是 provider 之一 | Azure 专用，跟 ARM 能力同步最快 |
| 生态 | Registry 模块多，社区实践成熟 | Azure Verified Modules、ARM 模板互转 |
| 漂移 | `plan` 精确到属性，需主动 import | `what-if` 预演，Deployment Stacks 可管生命周期 |
| 团队 | 已有 Terraform 经验的团队 | 微软栈、C#/ARM 背景、只做 Azure |
| 风险 | state 管理与 provider 升级 | 复杂逻辑表达弱，跨云不可用 |

已经在用 Terraform 的团队不要为了 AKS 单独引入 Bicep；纯 Azure 且没有 Terraform 资产的新团队，Bicep 的零状态和 ARM 同步是真实优势。两者都有人用，关键是别在同一资源上混用。

### Azure DevOps 还是 GitHub Actions

| 维度 | Azure DevOps | GitHub Actions |
| --- | --- | --- |
| 代码托管 | Repos（也可接 GitHub） | GitHub 原生 |
| 审批 | Environments + Approvals/Checks | Environments + required reviewers |
| 自托管 | Agent Pools，企业内网部署成熟 | Self-hosted runners |
| 扩展 | Marketplace 扩展、自建任务 | Marketplace Action、可复用 workflow |
| Azure 集成 | 服务连接、变量组、Key Vault 链接是一等公民 | OIDC 联邦 + azure/login，需自己拼 |
| 适合 | 企业已在 ADO、需要本地 agent、审批与审计 | 开源/ GitHub 为主、希望与代码评审同屏 |

Tekton 属于另一条路：Kubernetes 原生、完全自托管、可复现性好，但你要自己维护控制器、PVC、Dashboard 和权限。没有平台团队时，优先托管型 CI。

## 学习路径与章节

| 章节 | 解决的问题 | 读完能做什么 |
| --- | --- | --- |
| [AKS 生产化](aks) | 集群建好之后，网络、身份、密钥、入口、观测、升级怎么配 | 给出一份可评审的 AKS 生产基线，并能验证每一项 |
| [用 Terraform 管理 AKS](terraform-aks) | 如何用代码描述集群，state、模块、import、workspace 怎么组织 | 写出可 review、可复现、可销毁的 AKS 代码 |
| [Azure DevOps 实战](azure-devops) | 如何把 Terraform 与 AKS 部署串成带审批的流水线 | 搭出 Validate → Plan → Apply → Build → Deploy → Smoke |

建议顺序：先读 AKS 篇建立「生产集群长什么样」，再读 Terraform 篇把样子写成代码，最后读 Azure DevOps 篇把代码放进流水线。反过来也能读，但容易把 Terraform 参数当成 Azure 概念来记。

## 动手实验

三条实验的完整依赖与顺序见 [`labs/azure/README.md`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/azure/README.md)。这里先做一次环境自检，避免做到一半才发现订阅或配额不对。

**步骤 1 · 确认订阅与区域**

```bash
az account show --query "{name:name, id:id, tenant:tenantId}" -o table
az account list-locations --query "[?name=='swedencentral'].{name:name, display:displayName}" -o table
```

预期能看到当前订阅和 `swedencentral`。如果 `id` 是空或提示未登录，先 `az login`。

**步骤 2 · 确认 AKS 版本与可用区**

```bash
az aks get-versions -l swedencentral -o table
az vm list-skus -l swedencentral --size Standard_D4s_v5 \
  --query "[?location=='swedencentral'].{name:name, zones:locationInfo[0].zones}" -o json
```

前者给出该区域支持的 Kubernetes 版本，后者确认 `Standard_D4s_v5` 在哪些可用区可售。不要照抄文章里的版本号，以这条命令为准。

**步骤 3 · 校验 Terraform 代码**

```bash
cd labs/azure/terraform
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
```

预期输出：

```text
Success! The configuration is valid.
```

这一步不需要 Azure 凭据，也不会创建资源；`terraform init` 只下载 provider。

**步骤 4 · 按顺序做三条实验**

```text
labs/azure/terraform  →  labs/azure/aks  →  labs/azure/devops
```

第一条创建集群并输出 OIDC issuer、ACR 登录服务器与 kubeconfig 命令；第二条在集群内配置身份、密钥、入口与监控；第三条把前两条的产物接进流水线。三条实验都做完约 2 小时，只做第一条约 40 分钟。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `az aks get-versions` 没有想要的版本 | 区域未开放或版本已退役 | 换区域，或选该区域支持的版本 |
| `terraform plan` 报 `SkuNotAvailable` | VM 规格在该区域/可用区不可用 | 换 `system_node_vm_size` 或 `location` |
| `terraform apply` 403 | 执行身份缺少角色分配权限 | 加 `User Access Administrator`，或让管理员预建角色 |
| `kubectl` 连不上 API Server | 集群是私网，或 kubeconfig 没切换 | 检查 `private_cluster_enabled`，重跑 `az aks get-credentials` |
| 拉镜像 401/403 | kubelet 身份没有 AcrPull | 查 `az aks check-acr` 与角色分配 |
| 成本超出预期 | 节点数、Log Analytics 摄入、Premium ACR | 先看 `az consumption usage list`，再调节点上限与保留天数 |

## 进阶挑战

1. 把 Terraform 基座拆成 `network`、`cluster`、`addons` 三个 module，用 remote state 串起来，思考哪些输出必须跨 module 传递。
2. 给 AKS 加私网 API Server 与 Azure Bastion，记录本地开发体验发生了什么变化。
3. 用 Azure Policy 或 Deployment Safeguards 禁止 `latest` 标签和特权容器，并验证违反策略的 Deployment 被拒绝。
4. 把 Azure DevOps 流水线迁移到 GitHub Actions + OIDC，比较两者在审批与环境管理上的差异。
5. 设计一套多区域 AKS 方案，说明 Front Door、流量管理和数据复制的边界。

## 小结

Azure 上的 Kubernetes 要围绕身份、网络、密钥和交付四条主线做选择，「把 YAML 换个云跑」远远不够。AKS 把控制面运维接走了，但没有替你决定 Pod 网段、谁可以读 Key Vault、镜像从哪来、升级何时发生。这个模块的三篇文章分别回答这些问题：AKS 篇定基线，Terraform 篇把基线变成代码，Azure DevOps 篇让代码变更可控地落地。

代码层面的共同约定：示例 subscription id 一律是占位符，Terraform 代码只保证 `validate` 通过，不代表已在真实订阅 apply；所有涉及删除、审批、密钥的操作都先在小范围验证。

## 延伸阅读

- [基础设施即代码：Terraform、Cluster API 与 Crossplane](../devops/iac)：Terraform 的通用概念与漂移处理。
- [AWS 与 EKS](aws)：同一套思路在 AWS 上的实现。
- [Terraform 工程实践](../devops/terraform)：模块测试、state 与 CI 的通用做法。
- [生产级集群部署工具](../start/install/index)：自建集群的安装路径，用来对照托管的边界。
- [入口与网关](../platform/loadbalancer)：Ingress、Gateway API 的通用选型。
- [Gateway API](gateway-api)：Gateway/HTTPRoute 的资源模型。
- [GitOps](gitops)：如果不想把部署放在 Azure DevOps，可以对照 GitOps 的收敛方式。
- [Prometheus 监控栈](../platform/prometheus)：Managed Prometheus 之外的自建方案。
