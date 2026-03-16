###############################################################################
# Platform Infrastructure — Dev VM + Optional Self-Hosted Runner
#
# Standalone Terraform state. Creates its own resource group containing:
#   - Windows 11 Dev VM with Azure Bastion (always deployed)
#   - Self-hosted GitHub Actions runner on ACI (optional, deploy_runner=true)
#
# Use platform-infra/scripts/peer_vnets.sh to peer with the procgen VNet and
# link private DNS zones for private endpoint resolution.
#
# See: architecture/decisions/closed-infrastructure-plan.md
# Issue: #25, #69
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  # Local state for now
  # backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

###############################################################################
# Data Sources
###############################################################################

data "azurerm_client_config" "current" {}

###############################################################################
# Resource Group
###############################################################################

resource "azurerm_resource_group" "platform" {
  name     = var.resource_group_name
  location = var.location

  tags = local.common_tags
}

###############################################################################
# Shared Locals
###############################################################################

locals {
  common_tags = {
    project     = "procgen"
    environment = "dev"
    managed_by  = "terraform"
    purpose     = "platform-infra"
  }
}
