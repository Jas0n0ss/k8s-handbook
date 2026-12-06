data "aws_availability_zones" "available" {
  # 排除 Local Zone / Wavelength，只用常规可用区
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_caller_identity" "current" {}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)

  tags = {
    Project     = var.name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

################################################################################
# VPC：私有子网放节点和 Pod，公有子网放 ALB/NAT，intra 子网放控制面 ENI
################################################################################

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = var.name
  cidr = var.vpc_cidr
  azs  = local.azs

  # /16 切 /19：每个私有子网 8190 个地址，VPC CNI 前缀模式下够用
  private_subnets = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 3, k)]
  public_subnets  = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 192)]
  intra_subnets   = [for k, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 200)]

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  # LBC 按这两个标签选子网：公网 ALB 用 public，内网 ALB/NLB 用 private
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.name
  }
}

################################################################################
# EKS 控制面 + 系统节点组
################################################################################

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  # 只用 Access Entry 管理集群权限，不再维护 aws-auth ConfigMap
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  access_entries = {
    for idx, arn in var.admin_principal_arns : "admin-${idx}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  endpoint_private_access      = true
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.endpoint_public_access_cidrs

  enabled_log_types   = ["api", "audit", "authenticator"]
  deletion_protection = var.deletion_protection

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.intra_subnets

  addons = {
    # vpc-cni 与 pod-identity-agent 必须先于节点就绪，否则节点 NotReady
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    coredns    = {}
    kube-proxy = {}
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = module.ebs_csi_pod_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.system_instance_types

      min_size     = 2
      max_size     = 4
      desired_size = 2

      labels = {
        "node-role"               = "system"
        "karpenter.sh/controller" = "true"
      }
    }
  }

  # Karpenter 按这个标签发现节点安全组；账号内只能有一个安全组带它
  node_security_group_tags = {
    "karpenter.sh/discovery" = var.name
  }
}

################################################################################
# Karpenter：IAM、SQS 中断队列、EventBridge 规则、Pod Identity
################################################################################

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.30"

  cluster_name = module.eks.cluster_name

  # EC2NodeClass 里按名称引用这个角色，所以不用随机前缀
  node_iam_role_use_name_prefix   = false
  node_iam_role_name              = "${var.name}-karpenter-node"
  create_pod_identity_association = true

  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

################################################################################
# Pod Identity：控制器与业务 Pod 的 IAM 角色
################################################################################

module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                      = "${var.name}-ebs-csi"
  attach_aws_ebs_csi_policy = true
}

module "lbc_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                            = "${var.name}-aws-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

# 业务示例：shop/web 这个 ServiceAccount 只能读写自己的 S3 桶
resource "aws_s3_bucket" "assets" {
  bucket        = "${var.name}-assets-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # 仅实验用，生产删掉
}

resource "aws_s3_bucket_public_access_block" "assets" {
  bucket = aws_s3_bucket.assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

module "web_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                 = "${var.name}-web"
  attach_custom_policy = true
  policy_statements = [
    {
      sid       = "ListAssets"
      actions   = ["s3:ListBucket"]
      resources = [aws_s3_bucket.assets.arn]
    },
    {
      sid       = "ReadWriteAssets"
      actions   = ["s3:GetObject", "s3:PutObject"]
      resources = ["${aws_s3_bucket.assets.arn}/*"]
    },
  ]

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "shop"
      service_account = "web"
    }
  }
}

################################################################################
# ECR：不可变 tag + 推送扫描 + 保留最近 30 个镜像
################################################################################

resource "aws_ecr_repository" "web" {
  name                 = "${var.name}/web"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true # 仅实验用

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }
}

resource "aws_ecr_lifecycle_policy" "web" {
  repository = aws_ecr_repository.web.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep last 30 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 30
      }
      action = { type = "expire" }
    }]
  })
}
