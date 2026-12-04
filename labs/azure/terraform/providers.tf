provider "azurerm" {
  # 留空时依次读取 ARM_SUBSCRIPTION_ID 环境变量或 az login 的当前订阅。
  subscription_id = var.subscription_id

  features {
    resource_group {
      # 实验环境允许 destroy 删除仍含资源的资源组；生产环境请改为 true。
      prevent_deletion_if_contains_resources = false
    }

    key_vault {
      # 软删除保留 7 天，destroy 时不立即清除，避免误删后无法恢复。
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }
}
