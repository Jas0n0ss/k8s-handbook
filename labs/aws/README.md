# AWS 实验：依赖与顺序

本目录对应「AWS 与 EKS」模块的三篇文章，按下面的顺序做：

```text
terraform/  ──创建──> VPC + EKS + Karpenter IAM + Pod Identity + ECR
   │                         │
   │                         ├──> eks/  ──Day-1──> Karpenter、LBC、gp3、示例应用、升级
   │                         │
   └──OIDC 部署角色──────────┴──> github-actions/ ──CI/CD──> Plan/Apply、构建推送、部署、冒烟
```

| 顺序 | 目录 | 依赖 | 产出 | 参考文章 |
| --- | --- | --- | --- | --- |
| 1 | [`terraform/`](terraform/) | AWS 账号、Terraform >= 1.10、aws CLI 已登录 | VPC、EKS、系统节点组、Karpenter IAM/SQS、Pod Identity、ECR | [用 Terraform 管理 EKS](https://k8s.404x.io/tech/terraform-eks) |
| 2 | [`eks/`](eks/) | 第 1 步的集群与输出 | Karpenter NodePool、ALB Ingress、gp3、Pod Identity 验证 | [EKS 生产化](https://k8s.404x.io/tech/eks) |
| 3 | [`github-actions/`](github-actions/) | 第 1 步的部署角色、第 2 步的应用 | Terraform 与应用部署两条 workflow | [GitHub Actions 交付到 EKS](https://k8s.404x.io/tech/eks-github-actions) |

## 最小依赖清单

1. **账号与权限**：建议用独立的实验账号。执行 Terraform 的身份需要创建 VPC、EKS、IAM 角色、KMS、SQS、EventBridge、ECR、S3 的权限。
2. **配额**：系统节点组 2 台 m7i.large，Karpenter 按需扩容。先查按需标准实例 vCPU 配额：`aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A`。
3. **工具**：Terraform >= 1.10、aws CLI v2、kubectl 与集群版本相差不超过一个小版本、Helm、envsubst。
4. **版本**：Helm chart 版本以仓库根目录 `versions.json` 为准。

## 费用提示

NAT 网关、EKS 控制面在没有负载时也按小时计费。做完当天按 [用 Terraform 管理 EKS](https://k8s.404x.io/tech/terraform-eks) 实验六的顺序销毁：先删 Ingress 和 NodePool，再 `terraform destroy`。
