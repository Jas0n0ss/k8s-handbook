output "region" {
  value = var.region
}

output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "karpenter_node_role_name" {
  description = "EC2NodeClass 的 spec.role"
  value       = module.karpenter.node_iam_role_name
}

output "karpenter_queue_name" {
  description = "Karpenter Helm values 的 settings.interruptionQueue"
  value       = module.karpenter.queue_name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.web.repository_url
}

output "assets_bucket" {
  value = aws_s3_bucket.assets.bucket
}

output "web_role_arn" {
  value = module.web_pod_identity.iam_role_arn
}

output "github_deploy_role_arn" {
  value = try(aws_iam_role.github_deploy[0].arn, null)
}
