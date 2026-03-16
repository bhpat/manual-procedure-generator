###############################################################################
# Azure AI Foundry Project (CLOSED — new CognitiveServices project model)
#
# Uses the modern AI Services project (Microsoft.CognitiveServices/accounts/
# projects) instead of the legacy Azure ML Hub/Project model. The copilot bot
# reaches the Agents API via AZURE_AI_PROJECT_ENDPOINT which routes through
# the AI Services private endpoint (services.ai.azure.com), bypassing the
# Azure ML control plane (api.azureml.ms) entirely.
#
# Prerequisites: AI Services account with project_management_enabled = true
#                (defined in ai_services.tf).
#
# Security: Private endpoints + RBAC (Azure AI Developer role).
###############################################################################

# AI Foundry Project — child of the AI Services account.
# This is the resource the SDK talks to via services.ai.azure.com.
resource "azapi_resource" "ai_project" {
  type      = "Microsoft.CognitiveServices/accounts/projects@2025-04-01-preview"
  name      = "aiproj-${local.base_name}"
  parent_id = azurerm_cognitive_account.ai_services.id
  location  = azurerm_cognitive_account.ai_services.location

  identity {
    type = "SystemAssigned"
  }

  body = {
    properties = {
      displayName = "Procedure Generation"
      description = "Project for managing the video upload and procedure generation agents"
    }
  }

  tags = local.common_tags
}

###############################################################################
# RBAC — Grant bot and project access to connected resources
###############################################################################

# Bot Managed Identity -> Azure AI Developer on the AI Services project
resource "azurerm_role_assignment" "bot_ai_project_developer" {
  scope                = azapi_resource.ai_project.id
  role_definition_name = "Azure AI Developer"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}

# Bot Managed Identity -> Cognitive Services User on AI Services account
resource "azurerm_role_assignment" "bot_ai_services_user" {
  scope                = azurerm_cognitive_account.ai_services.id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}
