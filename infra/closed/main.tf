###############################################################################
# Procedure Generation - Main Terraform Configuration (CLOSED NETWORKING)
#
# This variant deploys all resources with private endpoints and VNet
# integration. All PaaS services are locked behind private endpoints with
# public network access disabled. Suitable for secure/production environments.
#
# See: architecture/decisions/closed-infrastructure-plan.md
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  # Local state for now — remote backend can be added later
  # backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id          = var.subscription_id
  storage_use_azuread      = true # Use Entra ID instead of storage keys for data plane ops
}

###############################################################################
# Data Sources
###############################################################################

data "azurerm_client_config" "current" {}

###############################################################################
# Resource Group
###############################################################################

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.base_name}"
  location = var.location

  tags = local.common_tags
}

###############################################################################
# Random Suffix (unique two-digit number per deployment)
###############################################################################

resource "random_integer" "suffix" {
  min = 10
  max = 99

  keepers = {
    project     = var.project_name
    environment = var.environment
  }
}

###############################################################################
# Locals
###############################################################################

locals {
  suffix         = random_integer.suffix.result
  sanitized_name = replace(var.project_name, "-", "")

  # Name helpers — all resources use these for consistent naming
  # e.g. "procgen-dev-42" and "procgendev42"
  base_name     = "${var.project_name}-${var.environment}-${local.suffix}"
  base_name_raw = "${local.sanitized_name}${var.environment}${local.suffix}"

  common_tags = {
    project     = var.project_name
    environment = var.environment
    managed_by  = "terraform"
    networking  = "closed"
  }
}
