###############################################################################
# Azure Front Door (Premium — Private Link origins)
#
# Front Door is the public entry point for end users. It provides:
#   - Global edge caching for the React SPA
#   - Private Link connectivity to the frontend App Service
#   - Routing: /api/* and /clips/* → backend origin, /* → frontend origin
#
# The frontend App Service has public_network_access = false; it is only
# reachable via Front Door's Private Link connection.
#
# The backend App Service stays public (Event Grid webhooks require it)
# but is also routed through Front Door so the SPA can use relative paths.
#
# The copilot App Service is NOT routed through Front Door (Bot Framework
# communicates directly).
#
# After `terraform apply`, you must manually approve the Private Link
# connection on the frontend App Service.
###############################################################################

resource "azurerm_cdn_frontdoor_profile" "main" {
  name                = "fd-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = "Premium_AzureFrontDoor" # Required for Private Link origins

  tags = local.common_tags
}

# ── Frontend origin group + origin ─────────────────────────────────────────

resource "azurerm_cdn_frontdoor_origin_group" "frontend" {
  name                     = "og-frontend"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id

  load_balancing {
    sample_size                 = 4
    successful_samples_required = 3
  }

  health_probe {
    path                = "/"
    protocol            = "Https"
    interval_in_seconds = 120
  }
}

resource "azurerm_cdn_frontdoor_origin" "frontend" {
  name                          = "origin-frontend"
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.frontend.id

  enabled                        = true
  host_name                      = azurerm_linux_web_app.frontend.default_hostname
  http_port                      = 80
  https_port                     = 443
  origin_host_header             = azurerm_linux_web_app.frontend.default_hostname
  certificate_name_check_enabled = true
  priority                       = 1
  weight                         = 1000

  # Private Link to the frontend App Service
  private_link {
    location               = azurerm_linux_web_app.frontend.location
    private_link_target_id = azurerm_linux_web_app.frontend.id
    target_type            = "sites"
    request_message        = "Front Door Private Link to frontend App Service"
  }
}

# ── Backend API origin group + origin ──────────────────────────────────────
# Proxy /api/* and /clips/* through Front Door so the SPA can use relative
# paths. The backend stays publicly accessible (Event Grid needs direct access).

resource "azurerm_cdn_frontdoor_origin_group" "backend" {
  name                     = "og-backend"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id

  load_balancing {
    sample_size                 = 4
    successful_samples_required = 3
  }

  health_probe {
    path                = "/api/health"
    protocol            = "Https"
    interval_in_seconds = 120
  }
}

resource "azurerm_cdn_frontdoor_origin" "backend" {
  name                          = "origin-backend"
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.backend.id

  enabled                        = true
  host_name                      = azurerm_linux_web_app.backend.default_hostname
  http_port                      = 80
  https_port                     = 443
  origin_host_header             = azurerm_linux_web_app.backend.default_hostname
  certificate_name_check_enabled = true
  priority                       = 1
  weight                         = 1000

  # No Private Link for backend — it stays public for Event Grid webhooks.
  # Front Door connects to it over the public endpoint.
}

# ── Endpoint ───────────────────────────────────────────────────────────────

resource "azurerm_cdn_frontdoor_endpoint" "main" {
  name                     = "fde-${local.base_name}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id

  tags = local.common_tags
}

# ── Routes ─────────────────────────────────────────────────────────────────

# API route — proxy /api/* and /clips/* to the backend (must be before frontend catch-all)
resource "azurerm_cdn_frontdoor_route" "backend_api" {
  name                          = "route-backend-api"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.main.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.backend.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.backend.id]

  supported_protocols    = ["Http", "Https"]
  https_redirect_enabled = true
  patterns_to_match      = ["/api/*", "/clips/*"]

  forwarding_protocol    = "HttpsOnly"
  link_to_default_domain = true
}

# Default route — serve frontend SPA (catch-all)
resource "azurerm_cdn_frontdoor_route" "frontend" {
  name                          = "route-frontend"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.main.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.frontend.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.frontend.id]

  supported_protocols    = ["Http", "Https"]
  https_redirect_enabled = true
  patterns_to_match      = ["/*"]

  forwarding_protocol    = "HttpsOnly"
  link_to_default_domain = true

  # API route must be created first (more specific pattern takes precedence)
  depends_on = [azurerm_cdn_frontdoor_route.backend_api]
}
