###############################################################################
# Video Processing Pipeline (CLOSED — Container Apps in internal mode)
#
# Same two-job architecture as open variant, but the Container Apps
# Environment runs in internal mode with a VNet-injected subnet.
#
# See: architecture/decisions/pipeline-agent-decomposition.md
###############################################################################

###############################################################################
# Managed Identity for the Pipeline Jobs (shared)
###############################################################################

resource "azurerm_user_assigned_identity" "pipeline" {
  name                = "id-pipeline-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location

  tags = local.common_tags
}

# Pipeline -> Storage Blob Data Contributor (read raw videos, write clips + metadata)
resource "azurerm_role_assignment" "pipeline_blob_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

# Pipeline -> Cognitive Services OpenAI User (LLM step analysis)
resource "azurerm_role_assignment" "pipeline_openai_user" {
  scope                = azurerm_cognitive_account.ai_services.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

# Pipeline -> Contributor on Video Indexer (ARM API: generateAccessToken, get index)
# NOTE: Contributor is the minimum built-in role that grants
# Microsoft.VideoIndexer/accounts/generateAccessToken/action.
# No narrower built-in role exists for this action.
resource "azurerm_role_assignment" "pipeline_vi_contributor" {
  scope                = azurerm_video_indexer_account.main.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

# Pipeline -> ACR Pull (to pull the pipeline container image)
resource "azurerm_role_assignment" "pipeline_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.pipeline.principal_id
}

# Backend -> Contributor on Segment Job (to start executions via VI callback)
resource "azurerm_role_assignment" "backend_aca_segment_job_contributor" {
  scope                = azurerm_container_app_job.segment.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

# Backend -> Contributor on Submit Job (to start executions via Event Grid webhook)
resource "azurerm_role_assignment" "backend_aca_submit_job_contributor" {
  scope                = azurerm_container_app_job.submit.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_linux_web_app.backend.identity[0].principal_id
}

###############################################################################
# Container Apps Environment (CLOSED — internal mode with VNet)
###############################################################################

resource "azurerm_container_app_environment" "pipeline" {
  name                       = "cae-${local.base_name}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  # CLOSED: Internal mode — no public load balancer, VNet-injected
  internal_load_balancer_enabled = true
  infrastructure_subnet_id       = azurerm_subnet.container_apps.id

  tags = local.common_tags

  lifecycle {
    ignore_changes = [infrastructure_resource_group_name]
  }
}

###############################################################################
# Container Apps Job 1 — Submit (lightweight, started by backend on blob upload)
###############################################################################

resource "azurerm_container_app_job" "submit" {
  name                         = "job-submit-${local.base_name}"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  container_app_environment_id = azurerm_container_app_environment.pipeline.id
  replica_timeout_in_seconds   = 300
  replica_retry_limit          = 2

  manual_trigger_config {
    parallelism              = 1
    replica_completion_count = 1
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.pipeline.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.pipeline.id
  }

  template {
    container {
      name   = "pipeline"
      image  = "${azurerm_container_registry.main.login_server}/procgen-pipeline:latest"
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "AZURE_SUBSCRIPTION_ID"
        value = data.azurerm_client_config.current.subscription_id
      }
      env {
        name  = "RESOURCE_GROUP"
        value = azurerm_resource_group.main.name
      }
      env {
        name  = "AZURE_STORAGE_ACCOUNT_NAME"
        value = azurerm_storage_account.main.name
      }
      env {
        name  = "AZURE_STORAGE_BLOB_ENDPOINT"
        value = azurerm_storage_account.main.primary_blob_endpoint
      }
      env {
        name  = "VIDEO_INDEXER_ACCOUNT_NAME"
        value = azurerm_video_indexer_account.main.name
      }
      env {
        name  = "AZURE_OPENAI_ENDPOINT"
        value = azurerm_cognitive_account.ai_services.endpoint
      }
      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.pipeline.client_id
      }
      env {
        name  = "PIPELINE_VERBOSE"
        value = "true"
      }
      env {
        name  = "VIDEO_INGEST_MODE"
        value = "direct-upload"
      }
      env {
        name  = "PIPELINE_MODE"
        value = "submit"
      }
      env {
        name  = "VI_CALLBACK_URL"
        value = "https://app-backend-${local.base_name}.azurewebsites.net/api/pipeline/vi-callback"
      }
    }
  }

  tags = local.common_tags
}

###############################################################################
# Container Apps Job 2 — Segment (CPU-intensive, triggered by backend)
###############################################################################

resource "azurerm_container_app_job" "segment" {
  name                         = "job-segment-${local.base_name}"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  container_app_environment_id = azurerm_container_app_environment.pipeline.id
  replica_timeout_in_seconds   = 3600
  replica_retry_limit          = 1

  manual_trigger_config {
    parallelism              = 1
    replica_completion_count = 1
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.pipeline.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.pipeline.id
  }

  template {
    container {
      name   = "pipeline"
      image  = "${azurerm_container_registry.main.login_server}/procgen-pipeline:latest"
      cpu    = 2.0
      memory = "4Gi"

      env {
        name  = "AZURE_SUBSCRIPTION_ID"
        value = data.azurerm_client_config.current.subscription_id
      }
      env {
        name  = "RESOURCE_GROUP"
        value = azurerm_resource_group.main.name
      }
      env {
        name  = "AZURE_STORAGE_ACCOUNT_NAME"
        value = azurerm_storage_account.main.name
      }
      env {
        name  = "AZURE_STORAGE_BLOB_ENDPOINT"
        value = azurerm_storage_account.main.primary_blob_endpoint
      }
      env {
        name  = "VIDEO_INDEXER_ACCOUNT_NAME"
        value = azurerm_video_indexer_account.main.name
      }
      env {
        name  = "AZURE_OPENAI_ENDPOINT"
        value = azurerm_cognitive_account.ai_services.endpoint
      }
      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.pipeline.client_id
      }
      env {
        name  = "PIPELINE_VERBOSE"
        value = "true"
      }
      env {
        name  = "VIDEO_INGEST_MODE"
        value = "direct-upload"
      }
      env {
        name  = "PIPELINE_MODE"
        value = "segment-only"
      }
    }
  }

  tags = local.common_tags
}

###############################################################################
# Event Grid — Trigger pipeline on new raw video upload
###############################################################################

resource "azurerm_eventgrid_system_topic" "storage" {
  name                   = "evgt-storage-${local.base_name}"
  resource_group_name    = azurerm_resource_group.main.name
  location               = azurerm_resource_group.main.location
  source_arm_resource_id = azurerm_storage_account.main.id
  topic_type             = "Microsoft.Storage.StorageAccounts"

  tags = local.common_tags
}

# Event Grid subscription — delivers to backend webhook.
# Backend allows Event Grid via AzureEventGrid service tag IP restriction.
resource "azurerm_eventgrid_system_topic_event_subscription" "blob_created" {
  name                = "evts-blob-created-${local.base_name}"
  system_topic        = azurerm_eventgrid_system_topic.storage.name
  resource_group_name = azurerm_resource_group.main.name

  webhook_endpoint {
    url = "https://${azurerm_linux_web_app.backend.default_hostname}/api/pipeline/blob-created"
  }

  included_event_types = ["Microsoft.Storage.BlobCreated"]

  subject_filter {
    subject_begins_with = "/blobServices/default/containers/raw-videos/"
  }

  depends_on = [azurerm_linux_web_app.backend]
}
