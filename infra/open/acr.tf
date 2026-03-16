###############################################################################
# Azure Container Registry
###############################################################################

resource "azurerm_container_registry" "main" {
  name                = "acr${local.base_name_raw}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = false # Use MSI, no admin credentials

  tags = local.common_tags
}

# Allow App Service system-assigned identity to pull images from ACR
resource "azurerm_role_assignment" "app_service_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}
