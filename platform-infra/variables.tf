###############################################################################
# Variables — Platform Infrastructure
###############################################################################

# ── Shared ──────────────────────────────────────────────────────────────────

variable "subscription_id" {
  description = "Azure subscription ID"
  type        = string
}

variable "resource_group_name" {
  description = "Name of the resource group for platform resources"
  type        = string
  default     = "rg-devvm"
}

variable "location" {
  description = "Azure region for all platform resources"
  type        = string
  default     = "westus2"
}

variable "resource_name_suffix" {
  description = "Suffix for resource names (e.g. 'procgen-dev')"
  type        = string
}

# ── Dev VM Networking ───────────────────────────────────────────────────────

variable "vnet_address_space" {
  description = "Address space for the dev VM VNet (must not overlap with peered VNets)"
  type        = string
  default     = "10.1.0.0/16"
}

variable "devvm_subnet_prefix" {
  description = "Address prefix for the dev VM subnet"
  type        = string
  default     = "10.1.1.0/24"
}

variable "bastion_subnet_prefix" {
  description = "Address prefix for the AzureBastionSubnet"
  type        = string
  default     = "10.1.2.0/26"
}

# ── Dev VM Configuration ───────────────────────────────────────────────────

variable "vm_size" {
  description = "Azure VM size"
  type        = string
  default     = "Standard_D4s_v5"
}

variable "admin_username" {
  description = "Admin username for the VM"
  type        = string
  default     = "devadmin"
}

variable "os_disk_size_gb" {
  description = "OS disk size in GB"
  type        = number
  default     = 256
}

# ── Self-Hosted Runner (Optional) ──────────────────────────────────────────

variable "deploy_runner" {
  description = "Whether to deploy the self-hosted GitHub Actions runner on ACI"
  type        = bool
  default     = false
}

variable "acr_name" {
  description = "Name for the ACR in this resource group (e.g. acrplatformprocgen). Must be globally unique, 5-50 alphanumeric chars."
  type        = string
  default     = "acrplatformprocgen"
}

variable "runner_image" {
  description = "Runner container image name in ACR"
  type        = string
  default     = "gh-runner:latest"
}

variable "github_owner" {
  description = "GitHub org or user"
  type        = string
  default     = ""
}

variable "github_repo" {
  description = "GitHub repository name"
  type        = string
  default     = ""
}

variable "runner_token" {
  description = "GitHub Actions runner registration token (expires after 1 hour). Required only when deploy_runner=true."
  type        = string
  sensitive   = true
  default     = ""
}

variable "runner_name" {
  description = "Display name for the runner in GitHub"
  type        = string
  default     = "procgen-aci-runner"
}

variable "runner_count" {
  description = "Number of runner container instances"
  type        = number
  default     = 1
}
