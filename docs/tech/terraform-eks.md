---
level: "L4 · 实战"
difficulty: "进阶"
duration: "80 分钟"
prereq: "Terraform 基础、VPC 与 IAM 基本概念、AWS 账号"
verified: false
---

# 用 Terraform 管理 EKS

> `eksctl` 一条命令能建出集群，但它记不住你为什么把子网切成 /19、为什么 Karpenter 的节点角色不能带随机后缀。这一章用 terraform-aws-modules 把 VPC、EKS、节点组、Karpenter 的 IAM 和 Pod Identity 写成代码，重点讲 state 怎么放、哪些字段会触发重建、怎么升级、销毁时为什么会卡在 VPC 上。

::: info 本文清单
完整代码位于 [`labs/aws/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/aws/terraform)。已用 Terraform 1.17.3、AWS provider 6.75.0、eks 模块 21.30.2、vpc 模块 6.9.0 通过 `terraform fmt`、`terraform init -backend=false`、`terraform validate`，**未在真实账号 apply**。
:::

## 你将学到

- 用 S3 原生锁（`use_lockfile`）配置 state 后端，不再维护 DynamoDB 锁表。
- 用 vpc 与 eks 两个社区模块组合出 3 可用区、前缀模式 VPC CNI、Access Entry 的集群。
- 用 Pod Identity 给 EBS CSI、AWS Load Balancer Controller 和业务 Pod 发 IAM 角色。
- 读懂 EKS 的 plan：哪些字段原地更新，哪些会替换集群或节点组。
- 用改一个变量的方式升级控制面、附加组件和节点组，并知道它们的先后顺序。
- 把 eksctl 或控制台建的集群 import 进 state，并安全销毁整套资源。

## 为什么需要它

EKS 集群本身只有十几个参数，但一套能用的集群要几十个资源：VPC、子网、路由表、NAT、安全组、集群 IAM 角色、节点 IAM 角色、KMS 密钥、CloudWatch 日志组、附加组件、Access Entry、Pod Identity 关联、SQS 中断队列、EventBridge 规则。控制台点一遍要一下午，而且没人能复现。

更关键的是变更评审。EKS 的 `vpc_id`、`service_ipv4_cidr`、`ip_family` 改了就要替换集群；节点组的 `ami_type`、`capacity_type` 改了会替换节点组。Terraform 把这些后果提前写在 plan 里，让评审在集群被删之前介入。

## 核心概念

### state 后端

EKS 的 state 里有集群 CA、端点和各种角色 ARN，不能放本地，也不能进 Git。S3 后端从 Terraform 1.10 起支持原生锁：

```hcl [backend.tf]
terraform {
  backend "s3" {
    bucket       = "shop-tfstate-111122223333-us-west-2"
    key          = "aws/eks/terraform.tfstate"
    region       = "us-west-2"
    encrypt      = true
    use_lockfile = true
  }
}
```

`use_lockfile = true` 在 state 旁边写一个 `.tflock` 对象，靠 S3 的条件写入保证同一时刻只有一个人持锁。旧教程里的 `dynamodb_table` 参数已经标记为弃用。state 桶本身要开版本控制、默认加密、阻止公共访问，[Terraform 工程实践](../devops/terraform) 里有一个带测试的模块专门创建它。

### 模块组合

```text
labs/aws/terraform/
├── versions.tf        # Terraform >= 1.10，aws ~> 6.59
├── providers.tf       # default_tags 统一打标签
├── variables.tf       # 区域、版本、CIDR、管理员、GitHub 仓库
├── main.tf            # vpc → eks → karpenter → pod identity → ECR
├── github-oidc.tf     # 可选：GitHub Actions 部署角色
└── outputs.tf
```

社区模块的版本用 `~> 21.30` 这种写法固定到小版本范围，`.terraform.lock.hcl` 锁 provider 的精确版本并提交到 Git。模块大版本升级（比如 eks 20 → 21）改了大量变量名，要单独开 PR，先读模块的 UPGRADE 文档再动。

### 网络：子网怎么切

```hcl [main.tf]
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = var.name
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 3, k)]
  public_subnets  = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 192)]
  intra_subnets   = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 200)]

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.name
  }
}
```

以 `10.40.0.0/16` 为例，三个子网各有分工：

| 子网 | 网段 | 放什么 |
| --- | --- | --- |
| private | `10.40.0.0/19`、`10.40.32.0/19`、`10.40.64.0/19` | 节点与 Pod（VPC CNI 从这里分 IP） |
| public | `10.40.192.0/24` 起 3 个 | 公网 ALB/NLB、NAT 网关 |
| intra | `10.40.200.0/24` 起 3 个 | 控制面 ENI，没有出网路由 |

子网标签是给控制器看的：`kubernetes.io/role/elb` 让 LBC 把公网 ALB 放进 public 子网，`karpenter.sh/discovery` 让 Karpenter 知道新节点放在哪些子网。实验默认只建一个 NAT 网关省钱，生产把 `single_nat_gateway` 设为 `false`，否则一个可用区故障会让其他可用区的节点也出不了网。

### 集群：权限、日志与附加组件

```hcl [main.tf]
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  endpoint_private_access      = true
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.endpoint_public_access_cidrs

  enabled_log_types = ["api", "audit", "authenticator"]

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.intra_subnets
  # addons、eks_managed_node_groups 见下文
}
```

几个值得逐行解释的参数：

- `authentication_mode = "API"`：只用 Access Entry，集群里不再有 `aws-auth` ConfigMap。新集群直接选 `API`；存量集群从 `CONFIG_MAP` 迁移要先经过 `API_AND_CONFIG_MAP`，而且这个切换是单向的。
- `enable_cluster_creator_admin_permissions = true`：给执行 Terraform 的身份一条管理员 Access Entry，否则 apply 完你自己也进不了集群。CI 里用固定的 apply 角色执行，这条 Entry 就固定绑在这个角色上。
- `control_plane_subnet_ids`：控制面 ENI 放进没有出网路由的 intra 子网，和节点子网分开，节点子网扩容或替换不影响控制面。
- 模块默认创建 KMS 密钥给 Secret 做信封加密。加密一旦开启不能关闭，删 KMS 密钥等于丢掉所有 Secret。

附加组件的顺序是最容易踩的坑：

```hcl [main.tf]
addons = {
  vpc-cni = {
    before_compute = true
    configuration_values = jsonencode({
      env = {
        ENABLE_PREFIX_DELEGATION = "true"
        WARM_PREFIX_TARGET       = "1"
      }
    })
  }
  eks-pod-identity-agent = { before_compute = true }
  coredns                = {}
  kube-proxy             = {}
  aws-ebs-csi-driver = {
    pod_identity_association = [{
      role_arn        = module.ebs_csi_pod_identity.iam_role_arn
      service_account = "ebs-csi-controller-sa"
    }]
  }
}
```

`before_compute = true` 让模块在节点组之前安装这两个组件。少了它，节点先起来，kubelet 等不到 CNI 就一直 `NotReady`，节点组创建会在 20 分钟后超时失败。前缀模式的环境变量也必须在第一批节点加入前生效，否则已有节点要轮换一遍才能用上。

### 节点：系统节点组与 Karpenter

```hcl [main.tf]
eks_managed_node_groups = {
  system = {
    ami_type       = "AL2023_x86_64_STANDARD"
    instance_types = var.system_instance_types
    min_size       = 2
    max_size       = 4
    desired_size   = 2
    labels = {
      "node-role"               = "system"
      "karpenter.sh/controller" = "true"
    }
  }
}

node_security_group_tags = {
  "karpenter.sh/discovery" = var.name
}
```

系统节点组只跑 CoreDNS、Karpenter、LBC 这类组件，业务负载交给 Karpenter。Karpenter 不能运行在自己管理的节点上，否则它缩掉的可能正是自己所在的节点，所以用 `karpenter.sh/controller` 标签把它钉在系统节点组。

Karpenter 子模块创建控制器需要的全部 AWS 资源：

```hcl [main.tf]
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.30"

  cluster_name                    = module.eks.cluster_name
  node_iam_role_use_name_prefix   = false
  node_iam_role_name              = "${var.name}-karpenter-node"
  create_pod_identity_association = true
}
```

它会建控制器的 IAM 角色和 Pod Identity 关联、节点 IAM 角色和 Access Entry、接收 Spot 中断与实例状态事件的 SQS 队列，以及把事件转发到队列的 EventBridge 规则。`node_iam_role_use_name_prefix = false` 是因为集群里的 `EC2NodeClass` 按名字引用这个角色，带随机后缀就对不上了。

### Pod Identity

```hcl [main.tf]
module "web_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                 = "${var.name}-web"
  attach_custom_policy = true
  policy_statements = [
    { sid = "ListAssets", actions = ["s3:ListBucket"], resources = [aws_s3_bucket.assets.arn] },
    { sid = "ReadWriteAssets", actions = ["s3:GetObject", "s3:PutObject"], resources = ["${aws_s3_bucket.assets.arn}/*"] },
  ]

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "shop"
      service_account = "web"
    }
  }
}
```

角色的信任策略固定是 `pods.eks.amazonaws.com`，和集群无关；绑定关系由 `aws_eks_pod_identity_association` 记录在 EKS 里，ServiceAccount 上不需要任何注解。这意味着在集群里创建同名 ServiceAccount 的人就能拿到这个角色，命名空间的创建权限要收紧。

### plan 里的替换标记

| 变更 | 结果 | 处理 |
| --- | --- | --- |
| `kubernetes_version` 加一个小版本 | 控制面原地升级 | 正常流程，见实验四 |
| `endpoint_public_access_cidrs`、日志类型 | 原地更新 | 可直接 apply |
| `vpc_id`、`service_ipv4_cidr`、`ip_family`、集群 `name` | 替换集群 | 停止 apply，规划迁移 |
| `encryption_config` 删除 | 不允许 | 加密开启后不能关 |
| 节点组 `ami_type`、`capacity_type`、子网 | 替换节点组 | 新建节点组 → 迁移 → 删旧组 |
| 节点组 `instance_types` | 替换节点组 | 同上；模块用 `create_before_destroy` 降低影响 |

审 plan 时先看最后一行的数量，再搜 `must be replaced` 和 `forces replacement`。出现集群级替换就停下来，不要寄希望于「apply 时 AWS 会原地处理」。

## 动手实验

### 实验一：本地校验与代码走读

**目标**：不连 AWS，确认模块版本、变量和 provider schema 正确。

**环境**：Terraform 1.10+；代码位于 `labs/aws/terraform/`。

```bash
cd labs/aws/terraform
cp terraform.tfvars.example terraform.tfvars
terraform init -backend=false
```

```bash
terraform fmt -check -recursive
terraform validate
```

预期输出：

```text
Success! The configuration is valid.
```

`init` 会下载 vpc、eks、eks-pod-identity 三个模块，以及 eks 模块间接依赖的 kms 模块和 aws、tls、time、cloudinit、null 五个 provider。打开 `.terraform.lock.hcl` 确认 aws provider 是 6.x。

### 实验二：创建 state 桶并迁移

**目标**：把 state 放进开了版本控制的 S3 桶，验证锁生效。

```bash
export AWS_REGION=us-west-2
export ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
export BUCKET=shop-tfstate-$ACCOUNT-$AWS_REGION
aws s3api create-bucket --bucket "$BUCKET" --region "$AWS_REGION" \
  --create-bucket-configuration LocationConstraint="$AWS_REGION"
aws s3api put-bucket-versioning --bucket "$BUCKET" \
  --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

复制 `backend.tf.example` 为 `backend.tf`，把桶名换成 `$BUCKET`：

```bash
terraform init -migrate-state
```

预期看到 `Successfully configured the backend "s3"!`。在两个终端同时执行 `terraform plan`，后一个会报 `Error acquiring the state lock`，锁信息里的 `Path` 指向 `aws/eks/terraform.tfstate.tflock`。

### 实验三：plan 与 apply

**目标**：创建集群前读懂 plan，创建后拿到 kubeconfig。

```bash
terraform plan -out=tfplan
```

```bash
terraform show tfplan | grep -E "will be created|must be replaced" | wc -l
```

首次创建会列出数十个资源，全部是 `will be created`，没有任何 `must be replaced`。重点核对三处：`module.eks.aws_eks_cluster.this[0]` 的 `version` 是 `1.37`；`module.vpc.aws_subnet.private[*]` 的 `cidr_block` 是三个 /19；`module.karpenter.aws_iam_role.node[0]` 的 `name` 没有随机后缀。

```bash
terraform apply tfplan
```

```bash
eval "$(terraform output -raw kubeconfig_command)"
kubectl get nodes -L topology.kubernetes.io/zone,node-role
```

预期输出（节点名与可用区以实际为准）：

```text
NAME                                        STATUS   ROLES    AGE   VERSION               ZONE         NODE-ROLE
ip-10-40-12-34.us-west-2.compute.internal   Ready    <none>   3m    v1.37.x-eks-xxxxxxx   us-west-2a   system
ip-10-40-45-67.us-west-2.compute.internal   Ready    <none>   3m    v1.37.x-eks-xxxxxxx   us-west-2b   system
```

再确认前缀模式生效：

```bash
kubectl get node -o jsonpath='{.items[0].status.allocatable.pods}{"\n"}'
```

m7i.large 应当输出 `110`。如果是 `29`，说明 vpc-cni 的配置没有在节点加入前生效，轮换一次节点组即可。

### 实验四：升级控制面与节点

**目标**：用改一个变量的方式完成一次小版本升级，知道每一步在等什么。

EKS 只能一次升一个小版本，顺序是控制面 → 附加组件 → 节点。实验集群已经是 1.37，这里以「1.36 升 1.37」为例：先用 `kubernetes_version = "1.36"` 建集群，再改回 `1.37`。

```bash
aws eks list-insights --region us-west-2 --cluster-name shop-prod \
  --filter categories=UPGRADE_READINESS --query "insights[].{name:name,status:insightStatus.status}" --output table
```

Upgrade Insights 会列出集群里仍在调用待移除 API 的客户端，全部为 `PASSING` 再继续。

```bash
terraform plan -var kubernetes_version=1.37 -out=upgrade.tfplan
terraform show upgrade.tfplan | grep -E "~ version|~ addon_version|~ release_version"
```

plan 里会看到三类原地更新：集群 `version`，各附加组件的 `addon_version`（模块默认 `most_recent = true`，会解析为新版本的最新附加组件），系统节点组的 `version` 与 `release_version`。

```bash
terraform apply upgrade.tfplan
```

控制面升级约 10 分钟，节点组按 `max_unavailable` 逐台替换，会遵守 PDB。Karpenter 管理的节点不在 Terraform 里，它会检测到 AMI 漂移（`al2023@latest` 解析出的新 AMI）后自动轮换，见 [EKS 生产化](eks)。

### 实验五：import 存量集群

**目标**：把 eksctl 或控制台建的集群纳管，而不是删了重建。

```hcl [import.tf]
import {
  to = module.eks.aws_eks_cluster.this[0]
  id = "shop-prod"
}

import {
  to = module.eks.module.eks_managed_node_group["system"].aws_eks_node_group.this[0]
  id = "shop-prod:system"
}
```

```bash
terraform plan -out=import.tfplan
```

存量集群的 import 很少一次干净：eksctl 建的 VPC、IAM 角色、安全组名字都和模块默认值不同。处理顺序是先 import VPC 与子网，再用 `iam_role_arn`、`create_iam_role = false`、`security_group_id` 这类变量让模块复用现有资源，最后 import 集群本身。plan 里只要还有 `must be replaced`，就继续补变量，不要 apply。

### 实验六：销毁与费用

**目标**：知道 `terraform destroy` 会卡在哪里，按正确顺序清理。

Terraform 只认识自己创建的资源。集群里的控制器在 AWS 上创建的东西不在 state 里，会阻止 VPC 删除：

| 资源 | 谁创建 | 不先清理的后果 |
| --- | --- | --- |
| ALB、目标组、安全组 | AWS Load Balancer Controller | 子网和 VPC 删除报 `DependencyViolation` |
| EC2 实例 | Karpenter | 节点安全组、子网删不掉，实例继续计费 |
| EBS 卷 | EBS CSI（`reclaimPolicy: Retain` 时） | 卷留在账号里继续计费 |

正确顺序：

```bash
kubectl delete ingress --all -A
kubectl delete nodepools --all
kubectl wait --for=delete nodeclaims --all --timeout=10m
```

```bash
terraform destroy
```

最后确认没有残留：

```bash
aws ec2 describe-instances --filters Name=tag-key,Values=karpenter.sh/nodepool \
  Name=tag:eks:eks-cluster-name,Values=shop-prod Name=instance-state-name,Values=running --query "Reservations[].Instances[].InstanceId"
aws elbv2 describe-load-balancers --query "LoadBalancers[?contains(LoadBalancerName, 'k8s-shop')].LoadBalancerArn"
```

两条命令都应返回空列表 `[]`。费用上，NAT 网关和 EKS 控制面在没有任何负载时也按小时计费，实验做完当天销毁。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 节点组创建超时，节点 `NotReady` | vpc-cni 没有 `before_compute` | 补上后重建节点组 |
| apply 成功但 `kubectl` 报 `Unauthorized` | 当前身份不是集群创建者，也没有 Access Entry | 把角色加进 `admin_principal_arns` |
| `InvalidParameterException: Subnets specified must be in at least two different AZs` | `azs` 只解析出一个可用区 | 检查 `opt-in-status` 过滤和区域 |
| destroy 卡在子网或 VPC | LBC 或 Karpenter 创建的资源还在 | 按实验六的顺序先清理集群内资源 |
| plan 每次都要更新附加组件 | `most_recent = true` 解析到了新版本 | 生产固定 `addon_version`，升级时再改 |
| `Error acquiring the state lock` | 上次执行中断，`.tflock` 残留 | 确认无人执行后 `terraform force-unlock <ID>` |

## 进阶挑战

1. 把根模块拆成 `network`、`cluster`、`addons` 三个 state，用 SSM Parameter Store 传递 VPC ID 和子网，比较和 `terraform_remote_state` 的耦合度。
2. 给系统节点组加 `CriticalAddonsOnly=true:NoSchedule` 污点，找出哪些组件需要补容忍。
3. 打开 `compute_config` 切到 Auto Mode，用 `terraform plan` 看哪些资源会被删除。
4. 用 Checkov 或 Trivy 扫描这套代码，修掉公网 API 端点 `0.0.0.0/0` 这类告警，或者写明为什么接受。

## 小结

Terraform 管理 EKS 的难点在资源之间的顺序和边界：vpc-cni 必须先于节点，Karpenter 不能管自己所在的节点，控制器在 AWS 上创建的资源 Terraform 看不见。把这些顺序写进代码、把边界写进销毁手册，集群就能反复重建。

本文代码通过了 `validate`，但**没有在真实账号 apply**。plan 的资源数量、AMI 版本、附加组件版本都取决于区域和执行时间，不要照抄文中的数字。

## 延伸阅读

- [EKS 生产化](eks)：集群建好后 Karpenter、LBC、存储与升级的配置。
- [GitHub Actions 交付到 EKS](eks-github-actions)：把 plan/apply 放进带审批的流水线。
- [Terraform 工程实践](../devops/terraform)：模块测试、state 桶模块与 CI 规范。
- [用 Terraform 管理 AKS](terraform-aks)：同样的问题在 Azure 上的答案。
- [terraform-aws-modules/eks](https://github.com/terraform-aws-modules/terraform-aws-eks)：模块文档与 v20 → v21 升级说明。
