# Terraform 管理 EKS：实验代码

本目录是 [用 Terraform 管理 EKS](https://k8s.404x.io/tech/terraform-eks) 的配套代码。

| 文件 | 作用 |
| --- | --- |
| `versions.tf` | Terraform >= 1.10（S3 原生锁），aws `~> 6.59` |
| `providers.tf` | aws provider 与 `default_tags` |
| `variables.tf` | 区域、名称、版本、CIDR、管理员、NAT、删除保护、GitHub 仓库 |
| `main.tf` | VPC、EKS、系统节点组、附加组件、Karpenter、Pod Identity、S3 示例桶、ECR |
| `github-oidc.tf` | 可选：GitHub OIDC Provider、部署角色与命名空间级 Access Entry |
| `outputs.tf` | 集群名、kubeconfig 命令、Karpenter 节点角色与队列、ECR 地址、桶名 |
| `backend.tf.example` | S3 后端示例，`use_lockfile = true` |
| `terraform.tfvars.example` | 变量示例，账号 ID 为占位符 |

## 验证状态

```text
Terraform v1.17.3
+ provider registry.terraform.io/hashicorp/aws v6.75.0
+ module terraform-aws-modules/vpc/aws 6.9.0
+ module terraform-aws-modules/eks/aws 21.30.2
+ module terraform-aws-modules/eks-pod-identity/aws 2.12.0

terraform fmt -check -recursive   # 无输出
terraform init -backend=false     # 成功
terraform validate                # Success! The configuration is valid.
```

以上只证明语法、模块输入和 provider schema 正确；**没有在真实 AWS 账号上执行 `plan`/`apply`**。

## 使用

```bash
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform plan -out=tfplan
terraform apply tfplan
eval "$(terraform output -raw kubeconfig_command)"
```

## 设计取舍与已知边界

- **单 NAT 网关**：`single_nat_gateway = true` 省钱，生产改为 `false`。
- **公网 API 端点**：默认对 `0.0.0.0/0` 开放，便于本地实验；生产收敛到办公网出口，或只留私有端点。
- **删除保护**：`deletion_protection = false` 便于 destroy；生产设为 `true`。
- **附加组件版本**：模块默认 `most_recent = true`，每次 plan 都可能出现新版本；生产固定 `addon_version`。
- **示例桶与 ECR 开了 `force_destroy` / `force_delete`**：仅为实验方便，生产删掉。
- **控制器创建的资源不在 state 里**：ALB、Karpenter 实例要在 `terraform destroy` 之前从集群内删除。
