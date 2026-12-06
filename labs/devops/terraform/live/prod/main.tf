# 账号引导：先用本地 state 创建 state 桶，再把自己迁进去
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.59"
    }
  }

  # 第二步取消注释，执行 terraform init -migrate-state
  # backend "s3" {
  #   bucket       = "shop-tfstate-111122223333-us-west-2"
  #   key          = "bootstrap/tfstate-backend.tfstate"
  #   region       = "us-west-2"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = "us-west-2"
}

data "aws_caller_identity" "current" {}

module "tfstate" {
  # 生产中改为 git::https://github.com/your-org/terraform-modules.git//tfstate-backend?ref=v1.2.0
  source = "../../modules/tfstate-backend"

  bucket_name = "shop-tfstate-${data.aws_caller_identity.current.account_id}-us-west-2"

  tags = {
    Project   = "shop"
    ManagedBy = "terraform"
  }
}

output "backend_config" {
  value = module.tfstate.backend_config
}
