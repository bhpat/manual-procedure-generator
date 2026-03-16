###############################################################################
# Azure Storage Account & Containers (CLOSED — private endpoints only)
#
# Same as open variant but with public_network_access_enabled = false.
# All access goes through private endpoints in the PE subnet.
# VI storage allows trusted Azure services (Video Indexer needs this).
###############################################################################

resource "azurerm_storage_account" "main" {
  name                     = "st${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  account_kind             = "StorageV2"
  min_tls_version          = "TLS1_2"

  # Disable shared key / SAS access — use Entra ID (RBAC) only
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false

  # CLOSED: Disable public network access — PE only
  public_network_access_enabled = false

  blob_properties {
    cors_rule {
      allowed_headers    = ["*"]
      allowed_methods    = ["GET", "HEAD", "PUT", "DELETE", "OPTIONS", "POST", "PATCH"]
      allowed_origins    = [
        "https://mlworkspace.azure.ai",
        "https://ml.azure.com",
        "https://*.ml.azure.com",
        "https://ai.azure.com",
        "https://*.ai.azure.com",
      ]
      exposed_headers    = ["*"]
      max_age_in_seconds = 1800
    }
  }

  tags = local.common_tags
}

# Container for raw uploaded videos
resource "azurerm_storage_container" "raw_videos" {
  name                  = "raw-videos"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"

  depends_on = [azurerm_role_assignment.deployer_blob_owner]
}

# Container for processed/segmented video clips
resource "azurerm_storage_container" "processed_clips" {
  name                  = "processed-clips"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"

  depends_on = [azurerm_role_assignment.deployer_blob_owner]
}

# Container for procedure metadata (JSON files with step info)
resource "azurerm_storage_container" "metadata" {
  name                  = "metadata"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"

  depends_on = [azurerm_role_assignment.deployer_blob_owner]
}

###############################################################################
# Video Indexer Storage Account (CLOSED)
#
# NOTE: Video Indexer has no PE support and needs to access this storage.
# We allow trusted Azure services via network_rules so VI's system MSI
# (which has RBAC) can still read/write blobs.
###############################################################################

resource "azurerm_storage_account" "vi" {
  name                     = "stvi${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  account_kind             = "StorageV2"
  min_tls_version          = "TLS1_2"

  # ACCEPTED RISK (M1): Video Indexer requires shared keys for its internal
  # storage connection. There is no PE support for VI. Monitor for VI PE
  # availability and disable shared keys when possible.
  shared_access_key_enabled       = true
  allow_nested_items_to_be_public = false

  # ACCEPTED RISK (M1): Must remain true so network_rules bypass works.
  # Mitigated by default_action = "Deny" + AzureServices bypass.
  public_network_access_enabled = true

  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"] # Allows VI system MSI access
  }

  tags = local.common_tags
}

###############################################################################
# Diagnostics Storage Account (CLOSED)
###############################################################################

resource "azurerm_storage_account" "diag" {
  name                     = "stdiag${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"
  min_tls_version          = "TLS1_2"

  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false

  # ACCEPTED RISK (M2): Must remain true for Azure diagnostic log ingestion.
  # Mitigated by default_action = "Deny" + AzureServices bypass +
  # shared_access_key_enabled = false.
  public_network_access_enabled = true

  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"] # Allows diagnostic log ingestion
  }

  tags = local.common_tags
}

###############################################################################
# RBAC Role Assignments — Main Storage (app data)
###############################################################################

resource "azurerm_role_assignment" "app_service_blob_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

resource "azurerm_role_assignment" "bot_msi_blob_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}

resource "azurerm_role_assignment" "video_indexer_blob_reader_main" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_video_indexer_account.main.identity[0].principal_id
}

resource "azurerm_role_assignment" "deployer_blob_owner" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}

###############################################################################
# RBAC Role Assignments — VI Storage
###############################################################################

resource "azurerm_role_assignment" "video_indexer_blob_contributor_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_video_indexer_account.main.identity[0].principal_id
}

# Required by VI portal — needs Owner to fully connect to storage
resource "azurerm_role_assignment" "video_indexer_blob_owner_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_video_indexer_account.main.identity[0].principal_id
}

resource "azurerm_role_assignment" "pipeline_blob_reader_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

resource "azurerm_role_assignment" "deployer_blob_owner_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}

###############################################################################
# RBAC Role Assignments — Diag Storage
###############################################################################

resource "azurerm_role_assignment" "deployer_blob_owner_diag" {
  scope                = azurerm_storage_account.diag.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}
