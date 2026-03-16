###############################################################################
# Azure AI Services (for video analysis and text generation)
###############################################################################

# Azure AI Services multi-service account
# Provides access to Azure OpenAI, Computer Vision, Speech, etc.
resource "azurerm_cognitive_account" "ai_services" {
  name                  = "ai-${local.base_name}"
  resource_group_name   = azurerm_resource_group.main.name
  location              = "East US 2"
  kind                  = "AIServices"
  sku_name              = var.ai_services_sku
  local_auth_enabled        = false # Disable key-based auth; use MSI/RBAC only
  custom_subdomain_name      = "ai-${local.base_name}"
  project_management_enabled = true  # Required for AI Foundry project management

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}

# Azure OpenAI Service (for generating step descriptions from video analysis)
resource "azurerm_cognitive_account" "openai" {
  name                  = "oai-${local.base_name}"
  resource_group_name   = azurerm_resource_group.main.name
  location              = "West US"
  kind                  = "OpenAI"
  sku_name              = "S0"
  custom_subdomain_name = "oai-${local.base_name}"
  local_auth_enabled    = false # Disable key-based auth; use MSI/RBAC only

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}

###############################################################################
# RBAC Role Assignments for AI Services
###############################################################################

# App Service -> AI Services (Cognitive Services User)
resource "azurerm_role_assignment" "app_service_ai_services" {
  scope                = azurerm_cognitive_account.ai_services.id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

# App Service -> OpenAI (Cognitive Services OpenAI User)
resource "azurerm_role_assignment" "app_service_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

# Bot Managed Identity -> OpenAI (Cognitive Services OpenAI User)
# Needed for the video indexer pipeline to call Azure OpenAI for LLM step analysis.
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
