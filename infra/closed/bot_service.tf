###############################################################################
# Azure Bot Service (CLOSED — same as open, Bot Service is global)
#
# Bot Service has no private endpoint support. It communicates outbound
# to the copilot App Service, which IS behind a private endpoint.
# Bot Framework traffic is initiated outbound from copilot (long poll).
###############################################################################

# User Assigned Managed Identity for the Bot
resource "azurerm_user_assigned_identity" "bot" {
  name                = "id-bot-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location

  tags = local.common_tags
}

# Azure Bot Service
resource "azurerm_bot_service_azure_bot" "main" {
  name                = "bot-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = "global"
  sku                 = var.bot_sku

  microsoft_app_id        = azurerm_user_assigned_identity.bot.client_id
  microsoft_app_type      = "UserAssignedMSI"
  microsoft_app_tenant_id = data.azurerm_client_config.current.tenant_id
  microsoft_app_msi_id    = azurerm_user_assigned_identity.bot.id

  endpoint = "https://app-copilot-${local.base_name}.azurewebsites.net/api/messages"

  tags = local.common_tags
}

# Enable Microsoft Teams channel
resource "azurerm_bot_channel_ms_teams" "main" {
  bot_name            = azurerm_bot_service_azure_bot.main.name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_bot_service_azure_bot.main.location
}
