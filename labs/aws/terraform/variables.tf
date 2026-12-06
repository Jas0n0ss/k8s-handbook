variable "region" {
  description = "AWS 区域，需至少 3 个可用区"
  type        = string
  default     = "us-west-2"
}

variable "name" {
  description = "集群与相关资源的名称前缀，只用小写字母、数字和连字符"
  type        = string
  default     = "shop-prod"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.name))
    error_message = "name 只能包含小写字母、数字和连字符，长度 3–31。"
  }
}

variable "environment" {
  description = "环境标签，写入 default_tags"
  type        = string
  default     = "prod"
}

variable "kubernetes_version" {
  description = "EKS 控制面版本。2026 年 12 月标准支持的是 1.35、1.36、1.37"
  type        = string
  default     = "1.37"
}

variable "vpc_cidr" {
  description = "VPC 网段，不能与 VPN、对端 VPC、Transit Gateway 路由重叠"
  type        = string
  default     = "10.40.0.0/16"
}

variable "endpoint_public_access_cidrs" {
  description = "允许访问公网 API Server 的来源网段；生产环境改为办公网出口或关闭公网端点"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "system_instance_types" {
  description = "系统节点组实例类型，运行 CoreDNS、Karpenter、LBC 等组件"
  type        = list(string)
  default     = ["m7i.large", "m6i.large"]
}

variable "admin_principal_arns" {
  description = "授予集群管理员的 IAM 角色 ARN（Access Entry），例如运维 SSO 角色"
  type        = list(string)
  default     = []
}

variable "github_repository" {
  description = "可选：允许通过 OIDC 部署的 GitHub 仓库，格式 owner/repo；留空则不创建 CI 角色"
  type        = string
  default     = ""
}

variable "single_nat_gateway" {
  description = "true 只建一个 NAT 网关（实验省钱）；生产设为 false，每个可用区一个"
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "EKS 集群删除保护；生产设为 true，实验设为 false 以便 destroy"
  type        = bool
  default     = false
}
