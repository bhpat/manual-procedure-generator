###############################################################################
# Entra ID App Registration & RBAC for the Web UI (CLOSED)
#
# Identical to open variant — Entra ID is a global service with no
# private endpoint concept. The only differences are:
#   1. Front Door endpoint URL added as a redirect URI
#   2. Identifier URI uses "closed-" prefix to avoid collision with open variant
#
# Requires: Entra ID permissions to create app registrations, service
# principals, and grant admin consent for Graph API application permissions.
###############################################################################

# ── AzureAD provider data ──────────────────────────────────────────────────

data "azuread_client_config" "current" {}

# ── App Registration (SPA) ─────────────────────────────────────────────────

resource "azuread_application" "web" {
  display_name = "procgen-web-${local.base_name}"

  owners = [data.azurerm_client_config.current.object_id]

  sign_in_audience = "AzureADMyOrg"

  identifier_uris = ["api://procgen-web-closed-${local.base_name}"]

  group_membership_claims = ["SecurityGroup"]

  single_page_application {
    # The Front Door endpoint reference creates an implicit Terraform dependency,
    # ensuring the endpoint is created before this app registration.
    redirect_uris = [
      "https://app-frontend-${local.base_name}.azurewebsites.net/",
      "https://${azurerm_cdn_frontdoor_endpoint.main.host_name}/",
    ]
  }

  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      admin_consent_description  = "Allow the application to access the Procedure Generation API on behalf of the signed-in user."
      admin_consent_display_name = "Access Procedure Generation API"
      enabled                    = true
      id                         = "b1c2d3e4-0001-4000-8000-000000000001"
      type                       = "User"
      user_consent_description   = "Allow the application to access the Procedure Generation API on your behalf."
      user_consent_display_name  = "Access Procedure Generation API"
      value                      = "access_as_user"
    }
  }

  app_role {
    allowed_member_types = ["User"]
    description          = "Full access — view all products, manage group assignments"
    display_name         = "Admin"
    enabled              = true
    id                   = "a1b2c3d4-0001-4000-8000-000000000001"
    value                = "Admin"
  }

  app_role {
    allowed_member_types = ["User"]
    description          = "View products matching assigned groups"
    display_name         = "Reader"
    enabled              = true
    id                   = "a1b2c3d4-0002-4000-8000-000000000002"
    value                = "Reader"
  }

  optional_claims {
    access_token {
      name = "groups"
    }
    id_token {
      name = "groups"
    }
  }

  required_resource_access {
    resource_app_id = "00000003-0000-0000-c000-000000000000" # Microsoft Graph

    resource_access {
      id   = "5b567255-7703-4780-807c-7be8301ae99b" # Group.Read.All (application)
      type = "Role"
    }
  }

  tags = ["Procedure Generation", var.environment]
}

resource "azuread_service_principal" "web" {
  client_id = azuread_application.web.client_id

  app_role_assignment_required = false # Any tenant user can sign in; admin determined by in-app checks (Option C)

  owners = [data.azurerm_client_config.current.object_id]

  tags = ["Procedure Generation", var.environment]
}

# ── Locals for app role IDs ──────────────────────────────────────────────────
# App roles are a set in Terraform, so we reference the UUIDs directly.
locals {
  admin_role_id  = "a1b2c3d4-0001-4000-8000-000000000001"
  reader_role_id = "a1b2c3d4-0002-4000-8000-000000000002"
}

# ── Test users ──────────────────────────────────────────────────────────────

resource "azuread_user" "reader_americas" {
  count = var.create_test_users ? 1 : 0

  user_principal_name   = "procgen-reader-americas@${var.entra_domain}"
  display_name          = "ProcGen Americas Reader"
  mail_nickname         = "procgen-reader-americas"
  password              = var.test_user_password
  force_password_change = false
}

resource "azuread_user" "reader_china" {
  count = var.create_test_users ? 1 : 0

  user_principal_name   = "procgen-reader-china@${var.entra_domain}"
  display_name          = "ProcGen China Reader"
  mail_nickname         = "procgen-reader-china"
  password              = var.test_user_password
  force_password_change = false
}

# ── Graph API permissions for system MSI ────────────────────────────────────
# The backend App Service uses its system-assigned MSI to call Graph API
# (list security groups, resolve group members for admin panel).

data "azuread_service_principal" "microsoft_graph" {
  client_id = "00000003-0000-0000-c000-000000000000" # Microsoft Graph
}

resource "azuread_app_role_assignment" "backend_msi_group_read" {
  app_role_id         = "5b567255-7703-4780-807c-7be8301ae99b" # Group.Read.All
  principal_object_id = azurerm_linux_web_app.backend.identity[0].principal_id
  resource_object_id  = data.azuread_service_principal.microsoft_graph.object_id
}

resource "azuread_app_role_assignment" "backend_msi_user_read" {
  app_role_id         = "df021288-bdef-4463-88db-98f22de89214" # User.Read.All
  principal_object_id = azurerm_linux_web_app.backend.identity[0].principal_id
  resource_object_id  = data.azuread_service_principal.microsoft_graph.object_id
}

# ── Role assignments ────────────────────────────────────────────────────────

# Assign the deployer (you) as Admin
resource "azuread_app_role_assignment" "deployer_admin" {
  app_role_id         = local.admin_role_id
  principal_object_id = data.azuread_client_config.current.object_id
  resource_object_id  = azuread_service_principal.web.object_id
}

# Americas Reader
resource "azuread_app_role_assignment" "reader_americas" {
  count = var.create_test_users ? 1 : 0

  app_role_id         = local.reader_role_id
  principal_object_id = azuread_user.reader_americas[0].object_id
  resource_object_id  = azuread_service_principal.web.object_id
}

# China Reader
resource "azuread_app_role_assignment" "reader_china" {
  count = var.create_test_users ? 1 : 0

  app_role_id         = local.reader_role_id
  principal_object_id = azuread_user.reader_china[0].object_id
  resource_object_id  = azuread_service_principal.web.object_id
}

# Assign the ProcGen-Admins group as Admin
resource "azuread_app_role_assignment" "admins_group_admin" {
  app_role_id         = local.admin_role_id
  principal_object_id = azuread_group.admins.object_id
  resource_object_id  = azuread_service_principal.web.object_id
}

# ── Entra Security Groups ──────────────────────────────────────────────────

resource "azuread_group" "admins" {
  display_name     = "ProcGen-Admins"
  description      = "Procedure Generation — Admin users (all product access)"
  security_enabled = true
  mail_enabled     = false
  mail_nickname    = "procgen-admins"

  members = [
    data.azuread_client_config.current.object_id, # deployer (you)
  ]
}

resource "azuread_group" "americas" {
  count = var.create_test_users ? 1 : 0

  display_name     = "ProcGen-Americas"
  description      = "Procedure Generation — Americas region access"
  security_enabled = true
  mail_enabled     = false
  mail_nickname    = "procgen-americas"

  members = [
    azuread_user.reader_americas[0].object_id,
  ]
}

resource "azuread_group" "china" {
  count = var.create_test_users ? 1 : 0

  display_name     = "ProcGen-China"
  description      = "Procedure Generation — China region access"
  security_enabled = true
  mail_enabled     = false
  mail_nickname    = "procgen-china"

  members = [
    azuread_user.reader_china[0].object_id,
  ]
}
