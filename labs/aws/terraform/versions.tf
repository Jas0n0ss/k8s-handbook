terraform {
  # 1.10+ 才支持 S3 后端原生锁（use_lockfile），不再需要 DynamoDB 表
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.59"
    }
  }
}
