###############################################################################
# Azure Cosmos DB (NoSQL) — Access Control Metadata
#
# Stores product-to-group mappings for Entra ID group-based access control.
# Uses serverless capacity (near-free for low-volume workloads) and RBAC auth
# (no keys, consistent with the rest of the project).
###############################################################################

resource "azurerm_cosmosdb_account" "access_control" {
  name                = "cosmos-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  offer_type          = "Standard"

  # Serverless capacity — pay per RU consumed, no provisioned throughput
  capacity {
    total_throughput_limit = -1 # Serverless
  }

  # Disable key-based access — RBAC only (consistent with storage account)
  local_authentication_disabled = true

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
# Stores product-to-Entra-group mappings.
# Partition key: /id (product ID) — works well for point reads.

resource "azurerm_cosmosdb_sql_container" "product_groups" {
  name                = "product-groups"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  database_name       = azurerm_cosmosdb_sql_database.access_control.name
  partition_key_paths = ["/id"]
}

# ── RBAC Role Assignments ──────────────────────────────────────────────────

# App Service system-assigned identity → Cosmos DB Built-in Data Contributor
resource "azurerm_cosmosdb_sql_role_assignment" "app_service_contributor" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  role_definition_id  = "${azurerm_cosmosdb_account.access_control.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = azurerm_linux_web_app.backend.identity[0].principal_id
  scope               = azurerm_cosmosdb_account.access_control.id
}

# Current deployer → Cosmos DB Built-in Data Contributor (for local dev & migration)
resource "azurerm_cosmosdb_sql_role_assignment" "deployer_contributor" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.access_control.name
  role_definition_id  = "${azurerm_cosmosdb_account.access_control.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = data.azurerm_client_config.current.object_id
  scope               = azurerm_cosmosdb_account.access_control.id
}
