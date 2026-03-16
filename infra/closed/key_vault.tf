###############################################################################
# Azure Key Vault (CLOSED — private endpoint only)
###############################################################################

resource "azurerm_key_vault" "main" {
  name                       = "kv-${local.base_name}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = true

  # CLOSED: Disable public network access
  public_network_access_enabled = false

  tags = local.common_tags
}

# Bot User Assigned Managed Identity -> Key Vault Secrets User
resource "azurerm_role_assignment" "bot_key_vault_secrets_user" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}

# Deployer -> Key Vault Administrator (for Terraform & local dev)
resource "azurerm_role_assignment" "deployer_key_vault_admin" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Administrator"
  principal_id         = data.azurerm_client_config.current.object_id
}
