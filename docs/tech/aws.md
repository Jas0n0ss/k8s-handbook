---
level: "L5 · 参考"
difficulty: "全阶段"
duration: "30 分钟"
prereq: "无"
---

# AWS 与 EKS

> EKS 和 AKS 一样把控制面接走了，但留给你的决定更多：Pod IP 直接来自 VPC 子网，地址规划错了就会出现「节点有空闲 CPU，Pod 却拿不到 IP」；集群权限从 IAM 映射过来，Pod 访问 AWS 要选 Pod Identity 还是 IRSA；节点扩缩要在 Managed Node Group、Karpenter、Auto Mode 之间取舍。这个模块用三篇文章把这些决策落到 Terraform 代码、集群配置和 GitHub Actions 流水线上。

```mermaid
%% title: 模块学习路径
flowchart LR
  tf["Terraform 基座<br/>VPC · EKS · IAM · ECR"]:::cloud
  eks["EKS 生产化<br/>节点 · 入口 · 存储 · 升级"]:::backend
  gha["GitHub Actions<br/>Plan · 审批 · 部署"]:::frontend
  tf -->|"输出集群"| eks
  tf -->|"OIDC 角色"| gha
  eks -->|"部署目标"| gha
```

## 你将学到

- 判断什么时候用 EKS、什么时候自建，以及 EKS Auto Mode 与「Managed Node Group + Karpenter」的边界。
- 用 Terraform（AWS provider 6.x、terraform-aws-modules/eks 21.x）创建一套 3 可用区、前缀模式 VPC CNI、Access Entry 与 Pod Identity 的 EKS 基座。
- 在 EKS 上安装 Karpenter、AWS Load Balancer Controller、EBS CSI，并完成一次可控升级。
- 用 GitHub Actions + OIDC 串起 Terraform 审批、ECR 构建、部署与冒烟测试，不在仓库里存任何 AWS 密钥。
- 和 [Azure 与 Terraform](azure) 对照，看清两朵云在网络、身份、节点管理上的真实差异。

## 为什么需要它

很多团队第一次上 EKS 是照着 `eksctl create cluster` 跑通的，三个月后遇到的问题几乎一样：子网 /24 太小，Pod 起不来；`aws-auth` ConfigMap 被人改坏，整个团队进不了集群；节点组固定 3 台 m5.xlarge，白天不够、晚上浪费；ALB 是手工在控制台建的，Ingress 一改就对不上。

这些问题都出在 Day-0 和 Day-1 的边界上。这个模块不讲 Kubernetes 基础，也不重复 Terraform 语法，假设你会写 Deployment、Service、Ingress，知道 `terraform plan` 是什么，然后把 AWS 特有的决策点、生产默认值和一条完整交付链路摊开。

## 核心概念

### 托管控制面与数据面

EKS 控制面按小时计费（标准支持期内每个集群约 0.10 美元/小时），跨 3 个可用区部署，API Server 与 etcd 由 AWS 负责。数据面有四种形态：

| 形态 | 谁管节点 | 适合 |
| --- | --- | --- |
| Managed Node Group | AWS 管 ASG 与滚动升级，你选实例类型和 AMI | 系统组件、稳定负载 |
| Karpenter | 开源控制器按 Pending Pod 直接调 EC2 Fleet | 弹性负载、Spot、混合架构 |
| EKS Auto Mode | AWS 托管的 Karpenter + 核心组件 + 节点 OS | 不想维护节点与附加组件的团队 |
| Fargate | 每个 Pod 一台微型 VM | 少量隔离任务，不支持 DaemonSet |

本模块用「Managed Node Group 跑系统组件 + Karpenter 跑业务」的组合，因为它把每一个决策都摊开了；读懂之后再看 Auto Mode，就知道它替你做了哪些选择。

### 网络是 Day-0

EKS 默认的 VPC CNI 给每个 Pod 分配一个真实的 VPC IP。好处是 Pod 可以被 VPC 内任何资源直接访问，安全组、VPC Flow Logs 都能看到 Pod；代价是 Pod 数量受子网大小和实例 ENI 上限两头约束。

两个开关决定了你的地址规划：

- **前缀模式**（`ENABLE_PREFIX_DELEGATION=true`）：每个 ENI 槽位分配一个 /28 前缀（16 个 IP），m7i.large 的 Pod 上限从 29 提到 110，但子网要有连续的 /28 空间。
- **子网大小**：每个可用区一个 /19 私有子网（8190 个地址）是比较稳的起点；/24 只够演示。

VPC、子网、CNI 模式创建后改起来都要迁移节点，所以放在 Terraform 里一次定对。

### 身份是主线

AWS 上有三层身份，和 Azure 一一对应，但机制不同：

| 层 | 作用 | EKS 的做法 |
| --- | --- | --- |
| IAM → 集群 API | 谁能 `kubectl` | Access Entry + Access Policy（替代 `aws-auth` ConfigMap） |
| Kubernetes RBAC | 集群内谁能读写什么 | Role/ClusterRole，Access Policy 也可以按命名空间限定 |
| Pod → AWS API | Pod 以什么身份访问 S3、SQS、DynamoDB | Pod Identity（推荐）或 IRSA |

Pod Identity 和 IRSA 都给 Pod 发短期凭据。Pod Identity 不需要每个集群建一个 OIDC Provider，角色信任策略也不绑定集群，跨集群复用角色更简单；IRSA 仍然是 Fargate 和部分旧组件的唯一选项。新集群默认用 Pod Identity。

### 代码与流水线

Terraform 负责「资源存在且配置正确」，GitHub Actions 负责「变更经过评审后按顺序执行」。两者之间的契约和 Azure 篇一样：state 放在 S3（Terraform 1.10+ 用 `use_lockfile` 原生锁，不再需要 DynamoDB），plan 文件在审批前后必须是同一份。流水线通过 OIDC 扮演 IAM 角色，仓库里没有 Access Key。

## 选型边界

### EKS 还是自建

| 维度 | EKS | 自建（kubeadm / RKE2 / Talos on EC2） |
| --- | --- | --- |
| 控制面 | AWS 负责 etcd、API Server、补丁与 99.95% SLA | 自己负责升级、备份、证书与高可用 |
| 成本 | 控制面按小时计费，延长支持期费用翻 6 倍 | 3 台控制面 EC2 + 人力 |
| 网络 | VPC CNI 原生，也可换 Cilium 等 | 完全自由 |
| 身份 | IAM、Access Entry、Pod Identity 原生 | 自建 OIDC、证书体系 |
| 升级 | 一次升一个小版本，控制面原地升级 | 全权控制，也全部自己验证 |
| 适合 | 团队小、已在 AWS、需要 SLA | 离线、强定制、平台团队成熟 |

判断顺序和 Azure 篇一样：先看合规是否允许托管控制面，再看网络是否需要 EKS 做不到的能力，最后算人力。另外留意版本节奏：EKS 每个版本标准支持 14 个月，之后自动进入延长支持并按更高单价收费，升级拖延会直接变成账单。

### Managed Node Group + Karpenter 还是 Auto Mode

| 维度 | MNG + Karpenter | EKS Auto Mode |
| --- | --- | --- |
| 节点 | 自己选 AMI、自己升级 Karpenter | AWS 管节点 OS（Bottlerocket）与生命周期 |
| 附加组件 | VPC CNI、CoreDNS、EBS CSI、LBC 自己装、自己升 | 核心组件内置，不出现在集群里 |
| 定制 | 可改 kubelet、用户数据、自定义 AMI | 只能通过 NodeClass 有限定制 |
| 费用 | EC2 费用 | EC2 费用 + 每台节点的管理费 |
| 适合 | 需要自定义 AMI、DaemonSet 多、追求单价 | 小团队、节点运维不是核心能力 |

Auto Mode 在 Terraform 里只是 `compute_config = { enabled = true }` 加几个节点池名，读完本模块再切换很容易；反过来，从 Auto Mode 退回自管要重新补齐所有组件。

### Terraform 还是 CloudFormation / CDK

| 维度 | Terraform / OpenTofu | CloudFormation / CDK |
| --- | --- | --- |
| 状态 | 自己管 state 后端与锁 | AWS 托管 stack 状态 |
| 范围 | 多云，同一套工作流管 GitHub、Cloudflare、Datadog | AWS 专用，新服务支持最快 |
| 模块 | terraform-aws-modules 覆盖 VPC、EKS、IAM | CDK Construct、EKS Blueprints |
| 漂移 | `plan -refresh-only` 精确到属性 | Drift Detection，修复要手工 |
| 适合 | 多云、已有 Terraform 资产 | 纯 AWS、开发者偏好 TypeScript/Python |

已经在用 Terraform 的团队不要为了 EKS 再引入 CDK；如果团队只用 AWS 且习惯写 TypeScript，CDK 的类型检查是真实优势。两者都行，别在同一资源上混用。

### 和 AKS 的对照

| 主题 | EKS | AKS |
| --- | --- | --- |
| Pod 网络 | VPC CNI，Pod 占 VPC IP，前缀模式扩容 | Azure CNI Overlay，Pod 用独立网段 |
| 集群访问 | Access Entry | Entra ID + Azure RBAC |
| Pod 访问云 API | Pod Identity / IRSA | Workload Identity |
| 节点弹性 | Karpenter / Auto Mode | Cluster Autoscaler / NAP（底层也是 Karpenter） |
| 入口 | AWS Load Balancer Controller（ALB/NLB） | App Routing / AGC |
| 控制面费用 | 按小时收费 | Free tier 不收费，Standard tier 收费 |

## 学习路径与章节

| 章节 | 解决的问题 | 读完能做什么 |
| --- | --- | --- |
| [用 Terraform 管理 EKS](terraform-eks) | VPC、集群、节点组、IAM 怎么写成代码，state 和升级怎么管 | 写出可 review、可复现、可销毁的 EKS 代码 |
| [EKS 生产化](eks) | 集群建好后，节点弹性、入口、存储、身份、升级怎么配 | 给出一份可验证的 EKS 生产基线 |
| [GitHub Actions 交付到 EKS](eks-github-actions) | 如何把 Terraform 与应用部署串成带审批的流水线 | 搭出 Plan → 审批 → Apply → Build → Deploy → Smoke |

建议顺序：先读 Terraform 篇把集群建出来，再读 EKS 篇做 Day-1 配置，最后读 GitHub Actions 篇。Terraform 的通用工程实践（模块、测试、CI）见 [Terraform 工程实践](../devops/terraform)。

## 动手实验

三条实验的完整依赖与顺序见 [`labs/aws/README.md`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/aws/README.md)。先做一次环境自检，避免做到一半才发现账号、区域或配额不对。

**步骤 1 · 确认身份与区域**

```bash
aws sts get-caller-identity --query "{account:Account, arn:Arn}" --output table
```

```bash
aws ec2 describe-availability-zones --region us-west-2 \
  --filters Name=opt-in-status,Values=opt-in-not-required \
  --query "AvailabilityZones[].ZoneName" --output text
```

预期能看到账号 ID 与至少 3 个可用区。提示 `Unable to locate credentials` 时先 `aws sso login` 或 `aws configure sso`。

**步骤 2 · 确认 EKS 版本与配额**

```bash
aws eks describe-cluster-versions --region us-west-2 \
  --query "clusterVersions[?versionStatus=='STANDARD_SUPPORT'].clusterVersion" --output text
```

```bash
aws service-quotas get-service-quota --region us-west-2 \
  --service-code ec2 --quota-code L-1216C47A --query "Quota.Value"
```

前者列出标准支持期内的版本（2026 年 12 月是 1.35、1.36、1.37），后者是按需标准实例的 vCPU 配额。基座默认 2 台 m7i.large（4 vCPU），加上 Karpenter 扩出的节点，配额至少留 64。

**步骤 3 · 校验 Terraform 代码**

```bash
cd labs/aws/terraform
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
```

预期输出：

```text
Success! The configuration is valid.
```

这一步不需要 AWS 凭据，也不会创建资源。

**步骤 4 · 按顺序做三条实验**

```text
labs/aws/terraform  →  labs/aws/eks  →  labs/aws/github-actions
```

第一条创建 VPC、集群和 IAM 角色，约 20 分钟；第二条在集群里装 Karpenter、LBC、存储类并部署示例应用，约 40 分钟；第三条把前两条接进流水线。全部做完约 2 小时，费用主要来自 NAT 网关、EKS 控制面和 EC2。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `UnsupportedAvailabilityZoneException` | 某个可用区不支持 EKS 控制面 | 换区域，或在 `azs` 里排除该可用区 |
| 节点 `NotReady`，`cni plugin not initialized` | vpc-cni 附加组件晚于节点创建 | 保持 `before_compute = true` |
| Pod `FailedCreatePodSandBox`，提示 IP 不足 | 子网太小或前缀模式没开 | 扩子网，或开 `ENABLE_PREFIX_DELEGATION` |
| `kubectl` 报 `You must be logged in to the server` | 当前 IAM 身份没有 Access Entry | `aws eks list-access-entries` 核对，补一条 |
| Ingress 一直没有地址 | 子网缺 `kubernetes.io/role/elb` 标签或 LBC 权限不足 | 看 LBC 日志，核对子网标签 |
| 账单里出现 Extended Support | 集群版本超出标准支持期 | 安排升级，见 [EKS 生产化](eks) 的升级一节 |

## 进阶挑战

1. 把基座切到 EKS Auto Mode，比较集群里少了哪些 Deployment/DaemonSet，账单多了哪一项。
2. 关闭公网 API 端点，只留私有端点，用 SSM Session Manager 跳板访问，记录 CI 需要做哪些改动。
3. 把 VPC CNI 换成 Cilium（ENI 模式），对比 NetworkPolicy 的实现和 Pod 密度。
4. 用 Pod Identity 的会话标签（`kubernetes-namespace`）写一条 ABAC 策略，让多个命名空间共用一个角色但只能访问各自前缀的 S3 对象。

## 小结

EKS 上的 Kubernetes 要围绕网络、身份、节点和交付四条主线做选择。VPC CNI 让 Pod 成为 VPC 的一等公民，代价是地址规划必须提前做；Access Entry 和 Pod Identity 把权限收回到 IAM，`aws-auth` 和长期密钥都可以退场；Karpenter 让节点按需出现，系统组件仍然需要一个稳定的托管节点组。

代码层面的约定与 Azure 篇一致：示例账号 ID 一律是占位符，Terraform 代码只保证 `validate` 通过，不代表已在真实账号 apply；所有涉及删除、权限、费用的操作先在独立账号验证。

## 延伸阅读

- [Azure 与 Terraform](azure)：同一套思路在 Azure 上的实现，适合对照阅读。
- [Terraform 工程实践](../devops/terraform)：模块、测试、state 与 CI 的通用做法。
- [基础设施即代码：Terraform、Cluster API 与 Crossplane](../devops/iac)：三层 IaC 的分工。
- [自动伸缩与批处理调度：HPA、KEDA、Karpenter 与 Volcano](autoscaler)：Karpenter 的通用原理。
- [Amazon EKS 版本日历](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html)：标准支持与延长支持的截止日期。
