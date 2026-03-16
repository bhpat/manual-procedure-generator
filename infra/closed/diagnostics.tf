###############################################################################
# Diagnostic Settings (CLOSED — same as open, logs route internally)
###############################################################################

# Key Vault diagnostic logs (AuditEvent, etc.)
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name               = "diag-kv-${local.base_name}"
  target_resource_id = azurerm_key_vault.main.id
  storage_account_id = azurerm_storage_account.diag.id

  enabled_log {
    category = "AuditEvent"
  }

  metric {
    category = "AllMetrics"
  }
}

# App Service (backend) diagnostic logs → Log Analytics (no region constraint)
resource "azurerm_monitor_diagnostic_setting" "app_service" {
  name                       = "diag-app-${local.base_name}"
  target_resource_id         = azurerm_linux_web_app.backend.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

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
resource "azurerm_monitor_diagnostic_setting" "video_indexer" {
  name               = "diag-vi-${local.base_name}"
  target_resource_id = azurerm_video_indexer_account.main.id
  storage_account_id = azurerm_storage_account.diag.id

  enabled_log {
    category = "Audit"
  }
}

# Frontend App Service diagnostic logs → Log Analytics
resource "azurerm_monitor_diagnostic_setting" "app_service_frontend" {
  name                       = "diag-app-frontend-${local.base_name}"
  target_resource_id         = azurerm_linux_web_app.frontend.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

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

# Copilot App Service diagnostic logs → Log Analytics
resource "azurerm_monitor_diagnostic_setting" "app_service_copilot" {
  name                       = "diag-app-copilot-${local.base_name}"
  target_resource_id         = azurerm_linux_web_app.copilot.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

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
