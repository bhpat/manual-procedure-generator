###############################################################################
# Azure App Service (React Frontend + Python Backend + Python Bot)
###############################################################################

# Log Analytics Workspace (required by Application Insights)
resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "PerGB2018"
  retention_in_days   = 30

  tags = local.common_tags
}

# Application Insights
resource "azurerm_application_insights" "main" {
  name                = "appi-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"

  tags = local.common_tags
}

# App Service Plan (Linux)
resource "azurerm_service_plan" "main" {
  name                = "asp-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = "West US 3"
  os_type             = "Linux"
  sku_name            = var.app_service_sku

  tags = local.common_tags
}

# Web App (Python backend — REST API, clip proxy, admin panel, pipeline triggers)
resource "azurerm_linux_web_app" "backend" {
  name                = "app-backend-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = "West US 3"
  service_plan_id     = azurerm_service_plan.main.id

  # Ignore app_settings changes made outside Terraform (e.g. az webapp config appsettings set)
  lifecycle {
    ignore_changes = [app_settings]
  }

  site_config {
    application_stack {
      docker_registry_url = "https://${azurerm_container_registry.main.login_server}"
      docker_image_name   = "procgen-backend:latest"
    }

    container_registry_use_managed_identity = true

    cors {
      allowed_origins = ["https://app-frontend-${local.base_name}.azurewebsites.net"]
    }

    always_on = var.app_service_sku != "F1" # Free tier doesn't support always_on
  }

  app_settings = {
    # ── Observability ──────────────────────────────────────────────────
    "APPLICATIONINSIGHTS_CONNECTION_STRING" = azurerm_application_insights.main.connection_string # Application Insights telemetry

    # ── Blob Storage (raw videos, processed clips, metadata) ──────────
    "AZURE_STORAGE_ACCOUNT_NAME"  = azurerm_storage_account.main.name                # Storage account for blob operations (MSI auth)
    "AZURE_STORAGE_BLOB_ENDPOINT" = azurerm_storage_account.main.primary_blob_endpoint # Blob endpoint URL for BlobServiceClient

    # ── Web Server ────────────────────────────────────────────────────
    "WEBSITES_PORT" = "80" # Port the aiohttp server listens on inside the container

    # ── CORS ──────────────────────────────────────────────────────────
    "CORS_ALLOWED_ORIGIN" = "https://app-frontend-${local.base_name}.azurewebsites.net" # Frontend origin allowed for cross-origin requests

    # ── Entra ID (JWT validation for frontend auth) ───────────────────
    "ENTRA_CLIENT_ID" = azuread_application.web.client_id            # App registration client ID — validates JWT audience
    "ENTRA_TENANT_ID" = data.azurerm_client_config.current.tenant_id # Tenant ID — validates JWT issuer

    # ── Pipeline (Container Apps Jobs) ────────────────────────────────
    "SUBMIT_JOB_NAME"         = azurerm_container_app_job.submit.name  # Container Apps Job name for video submission stage
    "SEGMENT_JOB_NAME"        = azurerm_container_app_job.segment.name # Container Apps Job name for clip segmentation stage
    "PIPELINE_RESOURCE_GROUP" = azurerm_resource_group.main.name       # RG containing the Container Apps Jobs
    "AZURE_SUBSCRIPTION_ID"   = data.azurerm_client_config.current.subscription_id # Subscription for Container Apps Job API calls

    # ── Cosmos DB (product-to-group access control mappings) ──────────
    "COSMOS_DB_ENDPOINT" = azurerm_cosmosdb_account.access_control.endpoint   # Cosmos DB account endpoint (MSI auth)
    "COSMOS_DB_DATABASE" = azurerm_cosmosdb_sql_database.access_control.name  # Database name for access control container

    # ── Admin Group ───────────────────────────────────────────────────
    "ADMIN_GROUP_ID"   = azuread_group.admins.object_id    # Entra security group — members get Admin role (bypass access control)
    "ADMIN_GROUP_NAME" = azuread_group.admins.display_name # Display name shown in admin panel UI
  }

  identity {
    type = "SystemAssigned"
  }

  logs {
    detailed_error_messages = false
    failed_request_tracing  = false

    http_logs {
      file_system {
        retention_in_days = 3
        retention_in_mb   = 100
      }
    }
  }

  tags = local.common_tags
}

###############################################################################
# Frontend App Service (React SPA served by Nginx)
###############################################################################

resource "azurerm_linux_web_app" "frontend" {
  name                = "app-frontend-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_service_plan.main.location
  service_plan_id     = azurerm_service_plan.main.id

  site_config {
    application_stack {
      docker_registry_url = "https://${azurerm_container_registry.main.login_server}"
      docker_image_name   = "procgen-frontend:latest"
    }

    container_registry_use_managed_identity = true
    always_on = var.app_service_sku != "F1"
  }

  app_settings = {
    # ── Web Server ────────────────────────────────────────────────────
    "WEBSITES_PORT" = "80" # Port Nginx listens on inside the container
    # Note: Entra auth config (VITE_ENTRA_*) is baked into the JS bundle
    # at Docker build time via --build-arg, not set here as app settings.
  }

  identity {
    type = "SystemAssigned"
  }

  # Prevent Terraform from reverting App Insights settings added by Azure
  lifecycle {
    ignore_changes = [app_settings, tags]
  }

  tags = local.common_tags
}

# Frontend App Service -> ACR Pull (to pull the Nginx container image)
resource "azurerm_role_assignment" "frontend_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_linux_web_app.frontend.identity[0].principal_id
}

###############################################################################
# Copilot App Service (Teams Bot — separate from backend API)
###############################################################################

resource "azurerm_linux_web_app" "copilot" {
  name                = "app-copilot-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_service_plan.main.location
  service_plan_id     = azurerm_service_plan.main.id

  # Ignore app_settings changes made outside Terraform (e.g. az webapp config appsettings set)
  lifecycle {
    ignore_changes = [app_settings]
  }

  site_config {
    application_stack {
      docker_registry_url = "https://${azurerm_container_registry.main.login_server}"
      docker_image_name   = "procgen-copilot:latest"
    }

    container_registry_use_managed_identity = true
    always_on = var.app_service_sku != "F1"
  }

  app_settings = {
    # ── Observability ──────────────────────────────────────────────────
    "APPLICATIONINSIGHTS_CONNECTION_STRING" = azurerm_application_insights.main.connection_string # Application Insights telemetry

    # ── Web Server ────────────────────────────────────────────────────
    "WEBSITES_PORT" = "80" # Port the aiohttp server listens on inside the container

    # ── Bot Framework Authentication ──────────────────────────────────
    "MICROSOFT_APP_ID"        = azurerm_user_assigned_identity.bot.client_id    # Bot's User Assigned Managed Identity client ID (also used as Teams bot ID)
    "MICROSOFT_APP_TYPE"      = "UserAssignedMsi"                              # Auth type — tells Bot Framework SDK to use managed identity, not a secret
    "MICROSOFT_APP_TENANT_ID" = data.azurerm_client_config.current.tenant_id   # Tenant for the managed identity

    # ── Blob Storage (raw videos uploaded from Teams) ─────────────────
    "AZURE_STORAGE_ACCOUNT_NAME"  = azurerm_storage_account.main.name                # Storage account for blob operations (MSI auth)
    "AZURE_STORAGE_BLOB_ENDPOINT" = azurerm_storage_account.main.primary_blob_endpoint # Blob endpoint URL for BlobServiceClient

    # ── AI Foundry (agent conversation + LLM) ─────────────────────────
    "AZURE_AI_SERVICES_ENDPOINT" = azurerm_cognitive_account.ai_services.endpoint # AI Services endpoint for Foundry Agent SDK
    "AZURE_OPENAI_ENDPOINT"      = azurerm_cognitive_account.openai.endpoint      # Azure OpenAI endpoint (used by agent tools)
    "AZURE_AI_PROJECT_ENDPOINT"  = "https://${azurerm_cognitive_account.ai_services.custom_subdomain_name}.services.ai.azure.com/api/projects/${azapi_resource.ai_project.name}" # AI Foundry project endpoint (CogSvc project model)
    "MODEL_DEPLOYMENT_NAME"      = "gpt-4o"                                      # GPT model deployment name on AI Services account
    "AZURE_AI_AGENT_ID"          = var.azure_ai_agent_id                          # Pre-deployed AI Foundry Agent ID (set after agent creation)
  }

  identity {
    type         = "SystemAssigned, UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.bot.id]
  }

  logs {
    detailed_error_messages = false
    failed_request_tracing  = false

    http_logs {
      file_system {
        retention_in_days = 3
        retention_in_mb   = 100
      }
    }
  }

  tags = local.common_tags
}

# Bot App Service -> ACR Pull (to pull the bot container image)
resource "azurerm_role_assignment" "bot_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_linux_web_app.copilot.identity[0].principal_id
}
