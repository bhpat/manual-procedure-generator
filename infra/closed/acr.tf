###############################################################################
# Azure Container Registry (CLOSED — Premium SKU for private endpoint)
#
# Private endpoints require ACR Premium SKU. Public access is disabled.
###############################################################################

resource "azurerm_container_registry" "main" {
  name                = "acr${local.base_name_raw}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Premium" # CLOSED: Premium required for private endpoints
  admin_enabled       = false

  # CLOSED: Disable public access — PE + trusted Azure services only
  public_network_access_enabled = false

  # Allow trusted Azure services (ACR Tasks, Container Apps) to bypass firewall
  network_rule_bypass_option = "AzureServices"

  network_rule_set {
    default_action = "Deny"
  }

  tags = local.common_tags
}

# Allow App Service system-assigned identity to pull images from ACR
resource "azurerm_role_assignment" "app_service_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}
