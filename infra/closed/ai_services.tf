###############################################################################
# Azure AI Services (CLOSED — private endpoints, no public access)
###############################################################################

# Azure AI Services multi-service account
resource "azurerm_cognitive_account" "ai_services" {
  name                  = "ai-${local.base_name}"
  resource_group_name   = azurerm_resource_group.main.name
  location              = "East US 2"
  kind                  = "AIServices"
  sku_name              = var.ai_services_sku
  local_auth_enabled        = false
  custom_subdomain_name      = "ai-${local.base_name}"
  project_management_enabled = true

  # CLOSED: Disable public network access
  public_network_access_enabled = false

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
  }

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}

# Azure OpenAI Service
resource "azurerm_cognitive_account" "openai" {
  name                  = "oai-${local.base_name}"
  resource_group_name   = azurerm_resource_group.main.name
  location              = "West US"
  kind                  = "OpenAI"
  sku_name              = "S0"
  custom_subdomain_name = "oai-${local.base_name}"
  local_auth_enabled    = false

  # CLOSED: Disable public network access
  public_network_access_enabled = false

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
  }

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}

###############################################################################
# RBAC Role Assignments for AI Services
###############################################################################

resource "azurerm_role_assignment" "app_service_ai_services" {
  scope                = azurerm_cognitive_account.ai_services.id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

resource "azurerm_role_assignment" "app_service_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

resource "azurerm_role_assignment" "bot_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}

# Deploy a GPT model on the AI Services account — the project inherits it
# automatically since it's a child resource.
resource "azurerm_cognitive_deployment" "gpt" {
  name                 = "gpt-4o"
  cognitive_account_id = azurerm_cognitive_account.ai_services.id

  model {
    format  = "OpenAI"
    name    = "gpt-4o"
    version = "2024-11-20"
  }

  sku {
    name     = "Standard"
    capacity = 10
  }
}
