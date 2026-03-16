###############################################################################
# Azure Cosmos DB (CLOSED — private endpoint only)
#
# Same as open variant but with public_network_access_enabled disabled.
###############################################################################

resource "azurerm_cosmosdb_account" "access_control" {
  name                = "cosmos-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  offer_type          = "Standard"

  capacity {
    total_throughput_limit = -1 # Serverless
  }

  local_authentication_disabled = true

  # CLOSED: Disable public network access
  public_network_access_enabled = false

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = azurerm_resource_group.main.location
    failover_priority = 0
  }

  tags = local.common_tags
}

# ── Database ────────────────────────────────────────────────────────────────

resource "azurerm_cosmosdb_sql_database" "access_control" {
  name                = "access-control"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
}

# ── Container: product-groups ───────────────────────────────────────────────

resource "azurerm_cosmosdb_sql_container" "product_groups" {
  name                = "product-groups"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  database_name       = azurerm_cosmosdb_sql_database.access_control.name
  partition_key_paths = ["/id"]
}

# ── RBAC Role Assignments ──────────────────────────────────────────────────

resource "azurerm_cosmosdb_sql_role_assignment" "app_service_contributor" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  role_definition_id  = "${azurerm_cosmosdb_account.access_control.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = azurerm_linux_web_app.backend.identity[0].principal_id
  scope               = azurerm_cosmosdb_account.access_control.id
}

resource "azurerm_cosmosdb_sql_role_assignment" "deployer_contributor" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  role_definition_id  = "${azurerm_cosmosdb_account.access_control.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = data.azurerm_client_config.current.object_id
  scope               = azurerm_cosmosdb_account.access_control.id
}
