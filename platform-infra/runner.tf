###############################################################################
# Self-Hosted GitHub Actions Runner — Azure Container Instances
#
# Conditionally deployed when var.deploy_runner = true.
# Pulls the runner container image from ACR using a managed identity.
#
# Prerequisites (when deploy_runner = true):
#   1. Build and push the runner image to the platform ACR:
#      az acr build --registry $(terraform output -raw acr_name) \
#        --image gh-runner:latest platform-infra/runner/
#
#   2. Generate a GitHub runner registration token:
#      gh api repos/<owner>/<repo>/actions/runners/registration-token \
#        --method POST --jq '.token'
#
#   3. Set runner_token in terraform.tfvars or pass via -var:
#      terraform apply -var 'runner_token=<token>'
#
# Note: Runner tokens expire after 1 hour. If ACI restarts after expiry,
# generate a new token and update the variable.
###############################################################################

# ── Container Registry (always created in this resource group) ─────────────

resource "azurerm_container_registry" "platform" {
  name                = var.acr_name
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  sku                 = "Basic"
  admin_enabled       = false

  tags = local.common_tags
}

# ── Managed Identity (for ACI to pull images from ACR) ─────────────────────

resource "azurerm_user_assigned_identity" "runner" {
  count               = var.deploy_runner ? 1 : 0
  name                = "id-runner-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
}

resource "azurerm_role_assignment" "runner_acr_pull" {
  count                = var.deploy_runner ? 1 : 0
  scope                = azurerm_container_registry.platform.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.runner[0].principal_id
}

# ── Azure Container Instance ───────────────────────────────────────────────

resource "azurerm_container_group" "runner" {
  count               = var.deploy_runner ? var.runner_count : 0
  name                = "${var.runner_name}-${count.index}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  os_type             = "Linux"
  restart_policy      = "Always"
  ip_address_type     = "None"

  depends_on = [azurerm_role_assignment.runner_acr_pull]

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.runner[0].id]
  }

  image_registry_credential {
    server                    = azurerm_container_registry.platform.login_server
    user_assigned_identity_id = azurerm_user_assigned_identity.runner[0].id
  }

  container {
    name   = "runner"
    image  = "${azurerm_container_registry.platform.login_server}/${var.runner_image}"
    cpu    = 2
    memory = 4

    environment_variables = {
      GITHUB_OWNER = var.github_owner
      GITHUB_REPO  = var.github_repo
      RUNNER_NAME  = "${var.runner_name}-${count.index}"
    }

    secure_environment_variables = {
      RUNNER_TOKEN = var.runner_token
    }
  }

  tags = local.common_tags
}
