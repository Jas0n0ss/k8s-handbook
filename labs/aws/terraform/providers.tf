provider "aws" {
  region = var.region

  # 所有资源统一打标签，便于 Cost Explorer 按项目/环境拆账
  default_tags {
    tags = local.tags
  }
}
