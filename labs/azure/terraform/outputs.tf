output "resource_group_name" {
  description = "资源组名称，后续 az 命令都用它。"
  value       = azurerm_resource_group.this.name
}

output "cluster_name" {
  description = "AKS 集群名称。"
  value       = azurerm_kubernetes_cluster.this.name
}

output "acr_login_server" {
  description = "ACR 登录服务器，docker tag/push 使用。"
  value       = azurerm_container_registry.this.login_server
}

output "oidc_issuer_url" {
  description = "OIDC issuer URL，创建 federated credential 时使用。"
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "key_vault_uri" {
  description = "Key Vault URI，SecretProviderClass 的 keyvaultName 取主机名部分。"
  value       = azurerm_key_vault.this.vault_uri
}

output "kubeconfig_command" {
  description = "获取 kubeconfig 的完整命令。"
  value       = local.kubeconfig
}

output "workload_identity_client_id" {
  description = "工作负载托管身份的 client ID，用于 ServiceAccount 注解。"
  value       = azurerm_user_assigned_identity.workload.client_id
}

output "key_vault_secrets_provider_client_id" {
  description = "CSI 驱动身份的 client ID，排查 SecretProviderClass 时用得到。"
  value       = azurerm_kubernetes_cluster.this.key_vault_secrets_provider[0].secret_identity[0].client_id
}
