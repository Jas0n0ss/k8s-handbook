variable "subscription_id" {
  description = "目标订阅 ID。留空则使用 ARM_SUBSCRIPTION_ID 或 az login 的当前订阅。"
  type        = string
  default     = null
}

variable "prefix" {
  description = "所有资源名称的前缀，只用小写字母和数字，长度 3-8。"
  type        = string
  default     = "shop"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,7}$", var.prefix))
    error_message = "prefix 必须以小写字母开头，只含小写字母和数字，长度 3-8。"
  }
}

variable "location" {
  description = "主区域。AKS 可用区与 VM 规格按区域不同，部署前先用 az vm list-skus 确认。"
  type        = string
  default     = "swedencentral"
}

variable "resource_group_name" {
  description = "资源组名称，留空则为 <prefix>-rg。"
  type        = string
  default     = null
}

variable "kubernetes_version" {
  description = "AKS 控制面版本。默认用一个已 GA 的保守版本，升级前用 az aks get-versions 确认区域支持情况。"
  type        = string
  default     = "1.32"
}

variable "system_node_vm_size" {
  description = "系统节点池 VM 规格。生产建议至少 4 vCPU，避免 B 系列突发型。"
  type        = string
  default     = "Standard_D4s_v5"
}

variable "system_node_count" {
  description = "系统节点池初始节点数，与 3 个可用区配合时每个可用区 1 台。"
  type        = number
  default     = 3
}

variable "system_node_min" {
  description = "系统节点池自动伸缩下限。"
  type        = number
  default     = 3
}

variable "system_node_max" {
  description = "系统节点池自动伸缩上限。"
  type        = number
  default     = 6
}

variable "vnet_cidr" {
  description = "VNet 地址空间。"
  type        = string
  default     = "10.20.0.0/16"
}

variable "subnet_cidr" {
  description = "AKS 节点子网。Azure CNI Overlay 下 Pod IP 不占用子网地址。"
  type        = string
  default     = "10.20.0.0/20"
}

variable "pod_cidr" {
  description = "Overlay Pod CIDR，不得与 VNet、Service CIDR 重叠。"
  type        = string
  default     = "10.244.0.0/16"
}

variable "service_cidr" {
  description = "Service CIDR，不得与 VNet、Pod CIDR 重叠。"
  type        = string
  default     = "10.30.0.0/16"
}

variable "dns_service_ip" {
  description = "集群 DNS Service IP，必须落在 service_cidr 内且不能是首地址。"
  type        = string
  default     = "10.30.0.10"
}

variable "app_namespace" {
  description = "使用 Workload Identity 的工作负载命名空间，与 federated credential 的 subject 对应。"
  type        = string
  default     = "shop"
}

variable "app_service_account" {
  description = "工作负载使用的 ServiceAccount 名称。"
  type        = string
  default     = "shop-api"
}

variable "enable_diagnostic_setting" {
  description = "是否把 AKS 控制面日志发送到 Log Analytics。"
  type        = bool
  default     = true
}

variable "tags" {
  description = "附加到所有资源上的标签。"
  type        = map(string)
  default = {
    project     = "k8s-handbook"
    environment = "lab"
    owner       = "platform-team"
  }
}
