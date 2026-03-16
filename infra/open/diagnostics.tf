###############################################################################
# Diagnostic Settings — route platform logs to the diag storage account
#
# Centralizes audit, metric, and platform logs into stdiag* so the main
# storage account (st*) stays clean for application data only.
###############################################################################

# Key Vault diagnostic logs (AuditEvent, etc.)
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "diag-kv-${local.base_name}"
  target_resource_id         = azurerm_key_vault.main.id
  storage_account_id         = azurerm_storage_account.diag.id

  enabled_log {
    category = "AuditEvent"
  }

  metric {
    category = "AllMetrics"
  }
}

# App Service (backend) diagnostic logs
# NOTE: App Service is in West US 3 while the diag storage is in West US 2.
# Diagnostic settings require same-region storage, so we route to the existing
# Log Analytics Workspace instead (no region constraint).
resource "azurerm_monitor_diagnostic_setting" "app_service" {
  name                           = "diag-app-${local.base_name}"
  target_resource_id             = azurerm_linux_web_app.backend.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.main.id

  enabled_log {
    category = "AppServiceHTTPLogs"
  }

  enabled_log {
    category = "AppServiceConsoleLogs"
  }

  enabled_log {
    category = "AppServiceAppLogs"
  }

  metric {
    category = "AllMetrics"
  }
}

# Video Indexer diagnostic logs
# NOTE: Video Indexer does not support metric export, so only logs are captured.
resource "azurerm_monitor_diagnostic_setting" "video_indexer" {
  name                       = "diag-vi-${local.base_name}"
  target_resource_id         = azurerm_video_indexer_account.main.id
  storage_account_id         = azurerm_storage_account.diag.id

  enabled_log {
    category = "Audit"
  }
}
