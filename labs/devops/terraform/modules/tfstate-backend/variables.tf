variable "bucket_name" {
  description = "state 桶名称，全局唯一。建议 <项目>-tfstate-<账号>-<区域>"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name 必须是 3–63 位小写字母、数字、点或连字符，且以字母或数字开头结尾。"
  }
}

variable "noncurrent_version_retention_days" {
  description = "旧版本 state 保留天数，误删或写坏时可以回滚"
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_retention_days >= 7
    error_message = "旧版本至少保留 7 天。"
  }
}

variable "kms_key_arn" {
  description = "可选：用自管 KMS 密钥加密；为空时用 SSE-S3"
  type        = string
  default     = null
}

variable "writer_role_arns" {
  description = "允许读写 state 的 IAM 角色 ARN；为空时不加额外限制"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "附加标签"
  type        = map(string)
  default     = {}
}
