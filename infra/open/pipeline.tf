###############################################################################
# Video Processing Pipeline — Two Container Apps Jobs + Event Grid
#
# Split into two jobs with right-sized resources:
#   1. Submit job — lightweight, started by backend when Event Grid delivers
#      a BlobCreated event from raw-videos. Submits videos to Video Indexer
#      with a callback URL.
#   2. Segment job — CPU-intensive, started by backend when VI calls back
#      on completion. Runs ffmpeg to splice clips.
#
# Both jobs share the same container image and managed identity.
# The backend acts as the orchestrator, starting jobs via ARM API.
#
# See: architecture/decisions/pipeline-agent-decomposition.md
# Issue: #42, #46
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
# Container Apps Environment
###############################################################################

resource "azurerm_container_app_environment" "pipeline" {
  name                       = "cae-${local.base_name}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  tags = local.common_tags
}

###############################################################################
# Container Apps Job 1 — Submit (lightweight, started by backend on blob upload)
#
# Triggered automatically via Event Grid → backend webhook → ARM API.
# Event Grid fires on BlobCreated in raw-videos, backend starts this job.
###############################################################################

resource "azurerm_container_app_job" "submit" {
  name                         = "job-submit-${local.base_name}"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  container_app_environment_id = azurerm_container_app_environment.pipeline.id
  replica_timeout_in_seconds   = 300 # 5 min — submit is quick I/O
  replica_retry_limit          = 2

  # API-triggered — backend starts this job when Event Grid delivers a BlobCreated event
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
  replica_timeout_in_seconds   = 3600 # 1 hour — ffmpeg processing can take a while
  replica_retry_limit          = 1

  # Manual trigger — started by backend via ARM API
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

# Event Grid subscription — fires on BlobCreated in raw-videos container,
# delivers to backend webhook which starts the submit job.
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
}
