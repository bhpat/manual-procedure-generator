###############################################################################
# Azure Storage Account & Containers (app data — raw-videos, clips, metadata)
###############################################################################

resource "azurerm_storage_account" "main" {
  name                     = "st${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  account_kind             = "StorageV2"

  # Disable shared key / SAS access — use Entra ID (RBAC) only
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false

  blob_properties {
    cors_rule {
      allowed_headers    = ["*"]
      allowed_methods    = ["GET", "HEAD", "OPTIONS"]
      allowed_origins    = ["*"] # Tighten this in production
      exposed_headers    = ["*"]
      max_age_in_seconds = 3600
    }

    # AI Studio / ML Studio needs broader CORS for blob data-plane access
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
}

# Container for processed/segmented video clips
resource "azurerm_storage_container" "processed_clips" {
  name                  = "processed-clips"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private" # Access via managed identity / RBAC
}

# Container for procedure metadata (JSON files with step info)
resource "azurerm_storage_container" "metadata" {
  name                  = "metadata"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

###############################################################################
# Video Indexer Storage Account (encoded/input containers created by VI)
###############################################################################

resource "azurerm_storage_account" "vi" {
  name                     = "stvi${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  account_kind             = "StorageV2"

  # NOTE: Must be true — Video Indexer requires shared keys to connect to storage
  shared_access_key_enabled       = true
  allow_nested_items_to_be_public = false

  tags = local.common_tags
}

###############################################################################
# Diagnostics Storage Account (logs, metrics, audit events)
###############################################################################

resource "azurerm_storage_account" "diag" {
  name                     = "stdiag${local.base_name_raw}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"

  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false

  tags = local.common_tags
}

###############################################################################
# RBAC Role Assignments — Main Storage (app data)
###############################################################################

# App Service -> Storage Blob Data Reader (serve clips to frontend)
resource "azurerm_role_assignment" "app_service_blob_reader" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

# App Service -> Storage Blob Data Contributor (write metadata)
resource "azurerm_role_assignment" "app_service_blob_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

# Bot MSI -> Storage Blob Data Contributor (upload raw videos from Teams)
resource "azurerm_role_assignment" "bot_msi_blob_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.bot.principal_id
}

# Video Indexer -> Storage Blob Data Reader on main (read raw videos for ingest)
resource "azurerm_role_assignment" "video_indexer_blob_reader_main" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_video_indexer_account.main.identity[0].principal_id
}

# Current deployer -> Storage Blob Data Owner (for Terraform operations)
resource "azurerm_role_assignment" "deployer_blob_owner" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}

###############################################################################
# RBAC Role Assignments — VI Storage (Video Indexer encoded/input data)
###############################################################################

# Video Indexer -> Storage Blob Data Contributor on VI account (write encoded/input)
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

# Pipeline -> Storage Blob Data Reader on VI account (read VI outputs for segmentation)
resource "azurerm_role_assignment" "pipeline_blob_reader_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

# Deployer -> Storage Blob Data Owner on VI account
resource "azurerm_role_assignment" "deployer_blob_owner_vi" {
  scope                = azurerm_storage_account.vi.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}

###############################################################################
# RBAC Role Assignments — Diag Storage (logs, metrics)
###############################################################################

# Deployer -> Storage Blob Data Owner on diag account
resource "azurerm_role_assignment" "deployer_blob_owner_diag" {
  scope                = azurerm_storage_account.diag.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}
