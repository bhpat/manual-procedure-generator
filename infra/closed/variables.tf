###############################################################################
# Input Variables (Closed Networking Variant)
###############################################################################

variable "subscription_id" {
  description = "Azure subscription ID for the closed deployment"
  type        = string
}

variable "project_name" {
  description = "Project name used as a prefix for all resources"
  type        = string
  default     = "procgen"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "location" {
  description = "Azure region for all resources"
  type        = string
  default     = "East US"
}

variable "app_service_sku" {
  description = "SKU for the App Service Plan (must support VNet integration — B1 or higher)"
  type        = string
  default     = "B1"
}

variable "storage_replication_type" {
  description = "Replication type for the storage account"
  type        = string
  default     = "LRS"
}

variable "bot_sku" {
  description = "SKU for the Bot Service"
  type        = string
  default     = "F0"
}

variable "ai_services_sku" {
  description = "SKU for Azure AI Services"
  type        = string
  default     = "S0"
}

variable "azure_ai_agent_id" {
  description = "Pre-deployed AI Foundry agent ID. Leave empty to create agent on startup."
  type        = string
  default     = ""
}

variable "entra_domain" {
  description = "Entra ID tenant domain for test user UPNs (e.g. contoso.onmicrosoft.com)"
  type        = string
  default     = ""
}

variable "create_test_users" {
  description = "Whether to create test Reader users in Entra ID"
  type        = bool
  default     = false
}

variable "test_user_password" {
  description = "Temporary password for test users (must meet complexity requirements)"
  type        = string
  default     = ""
  sensitive   = true
}

###############################################################################
# Networking Variables (closed only)
###############################################################################

variable "vnet_address_space" {
  description = "Address space for the VNet"
  type        = list(string)
  default     = ["10.0.0.0/16"]
}

variable "subnet_app_services_cidr" {
  description = "CIDR for the App Service VNet integration subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "subnet_private_endpoints_cidr" {
  description = "CIDR for the private endpoints subnet"
  type        = string
  default     = "10.0.2.0/24"
}

variable "subnet_container_apps_cidr" {
  description = "CIDR for the Container Apps Environment subnet (/23 required)"
  type        = string
  default     = "10.0.4.0/23"
}

variable "subnet_bastion_cidr" {
  description = "CIDR for the Azure Bastion subnet (/26 minimum, must be named AzureBastionSubnet)"
  type        = string
  default     = "10.0.5.0/26"
}

variable "subnet_devvm_cidr" {
  description = "CIDR for the developer VM subnet"
  type        = string
  default     = "10.0.7.0/24"
}
