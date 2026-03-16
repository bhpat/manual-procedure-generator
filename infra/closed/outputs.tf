###############################################################################
# Outputs (CLOSED — includes Front Door and VNet info)
###############################################################################

# Resource Group
output "resource_group_name" {
  description = "Name of the resource group"
  value       = azurerm_resource_group.main.name
}

# Storage
output "storage_account_name" {
  description = "Name of the main storage account (raw-videos, clips, metadata)"
  value       = azurerm_storage_account.main.name
}

output "storage_account_primary_blob_endpoint" {
  description = "Primary blob endpoint for the main storage account"
  value       = azurerm_storage_account.main.primary_blob_endpoint
}

output "vi_storage_account_name" {
  description = "Name of the Video Indexer storage account (encoded/input containers)"
  value       = azurerm_storage_account.vi.name
}

output "vi_storage_account_primary_blob_endpoint" {
  description = "Primary blob endpoint for the Video Indexer storage account"
  value       = azurerm_storage_account.vi.primary_blob_endpoint
}

output "diag_storage_account_name" {
  description = "Name of the diagnostics storage account (logs, metrics)"
  value       = azurerm_storage_account.diag.name
}

output "diag_storage_account_primary_blob_endpoint" {
  description = "Primary blob endpoint for the diagnostics storage account"
  value       = azurerm_storage_account.diag.primary_blob_endpoint
}

# App Service
output "app_service_url" {
  description = "URL of the backend API (private — accessible only via VNet or Front Door)"
  value       = "https://${azurerm_linux_web_app.backend.default_hostname}"
}

output "app_service_name" {
  description = "Name of the backend App Service"
  value       = azurerm_linux_web_app.backend.name
}

# Bot App Service
output "copilot_app_service_url" {
  description = "URL of the copilot App Service (private)"
  value       = "https://${azurerm_linux_web_app.copilot.default_hostname}"
}

output "copilot_app_service_name" {
  description = "Name of the copilot App Service"
  value       = azurerm_linux_web_app.copilot.name
}

# Bot Service
output "bot_app_id" {
  description = "Microsoft App ID for the bot (managed identity client ID)"
  value       = azurerm_user_assigned_identity.bot.client_id
}

output "bot_name" {
  description = "Name of the Bot Service"
  value       = azurerm_bot_service_azure_bot.main.name
}

# AI Services
output "ai_services_endpoint" {
  description = "Endpoint for Azure AI Services"
  value       = azurerm_cognitive_account.ai_services.endpoint
}

output "openai_endpoint" {
  description = "Endpoint for Azure OpenAI"
  value       = azurerm_cognitive_account.openai.endpoint
}

# Video Indexer
output "video_indexer_account_name" {
  description = "Name of the Video Indexer account"
  value       = azurerm_video_indexer_account.main.name
}

output "video_indexer_account_id" {
  description = "ID of the Video Indexer account"
  value       = azurerm_video_indexer_account.main.id
}

# Key Vault
output "key_vault_name" {
  description = "Name of the Key Vault"
  value       = azurerm_key_vault.main.name
}

output "key_vault_uri" {
  description = "URI of the Key Vault"
  value       = azurerm_key_vault.main.vault_uri
}

# Application Insights
output "app_insights_connection_string" {
  description = "Application Insights connection string"
  value       = azurerm_application_insights.main.connection_string
  sensitive   = true
}

# AI Foundry
output "ai_foundry_project_name" {
  description = "Name of the AI Foundry Project"
  value       = azapi_resource.ai_project.name
}

output "ai_foundry_project_endpoint" {
  description = "Endpoint URL for the AI Foundry Project (used by AIProjectClient)"
  value       = "https://${azurerm_cognitive_account.ai_services.custom_subdomain_name}.services.ai.azure.com/api/projects/${azapi_resource.ai_project.name}"
}

# Container Registry
output "acr_login_server" {
  description = "Login server for the Azure Container Registry"
  value       = azurerm_container_registry.main.login_server
}

# Frontend App Service
output "frontend_url" {
  description = "URL of the frontend web application (private — use Front Door URL for access)"
  value       = "https://${azurerm_linux_web_app.frontend.default_hostname}"
}

output "frontend_name" {
  description = "Name of the frontend App Service"
  value       = azurerm_linux_web_app.frontend.name
}

# Entra ID Auth
output "entra_client_id" {
  description = "Entra App Registration client ID for the web UI"
  value       = azuread_application.web.client_id
}

output "entra_tenant_id" {
  description = "Entra tenant ID"
  value       = data.azurerm_client_config.current.tenant_id
}

output "entra_api_scope" {
  description = "API scope URI for the frontend (pass as VITE_ENTRA_API_SCOPE build arg)"
  value       = "api://procgen-web-closed-${local.base_name}/access_as_user"
}

output "test_user_americas_upn" {
  description = "UPN of the Americas test reader (empty if test users not created)"
  value       = var.create_test_users ? azuread_user.reader_americas[0].user_principal_name : ""
}

output "test_user_china_upn" {
  description = "UPN of the China test reader (empty if test users not created)"
  value       = var.create_test_users ? azuread_user.reader_china[0].user_principal_name : ""
}

# Pipeline (Container Apps Jobs)
output "submit_job_name" {
  description = "Name of the submit Container Apps Job"
  value       = azurerm_container_app_job.submit.name
}

output "segment_job_name" {
  description = "Name of the segment Container Apps Job"
  value       = azurerm_container_app_job.segment.name
}

output "pipeline_identity_client_id" {
  description = "Client ID of the pipeline managed identity"
  value       = azurerm_user_assigned_identity.pipeline.client_id
}

output "container_app_environment_name" {
  description = "Name of the Container Apps Environment"
  value       = azurerm_container_app_environment.pipeline.name
}

# Cosmos DB
output "cosmos_db_endpoint" {
  description = "Endpoint for the Cosmos DB account (access control)"
  value       = azurerm_cosmosdb_account.access_control.endpoint
}

output "cosmos_db_account_name" {
  description = "Name of the Cosmos DB account"
  value       = azurerm_cosmosdb_account.access_control.name
}

###############################################################################
# Closed-only outputs
###############################################################################

# VNet
output "vnet_name" {
  description = "Name of the VNet"
  value       = azurerm_virtual_network.main.name
}

output "vnet_id" {
  description = "ID of the VNet (used by platform-infra to reference via data source)"
  value       = azurerm_virtual_network.main.id
}

# Front Door
output "front_door_endpoint_hostname" {
  description = "Front Door endpoint hostname (public URL for accessing the SPA)"
  value       = azurerm_cdn_frontdoor_endpoint.main.host_name
}

output "front_door_url" {
  description = "Full HTTPS URL for the Front Door endpoint"
  value       = "https://${azurerm_cdn_frontdoor_endpoint.main.host_name}"
}

output "front_door_resource_guid" {
  description = "Front Door profile resource GUID (for X-Azure-FDID header validation)"
  value       = azurerm_cdn_frontdoor_profile.main.resource_guid
}

# Bastion subnet (for platform-infra reference)
output "bastion_subnet_id" {
  description = "ID of the AzureBastionSubnet"
  value       = azurerm_subnet.bastion.id
}

output "devvm_subnet_id" {
  description = "ID of the dev VM subnet"
  value       = azurerm_subnet.devvm.id
}
