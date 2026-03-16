#!/usr/bin/env bash
###############################################################################
# remove_front_door.sh
#
# Removes Azure Front Door and reverts the frontend App Service to direct
# public access. This is the CLI equivalent of the "Removing Front Door
# (Rollback)" section in infra/closed/README.md.
#
# What this script does:
#   1. Re-enables public network access on the frontend App Service
#   2. Removes the Front Door IP restriction on the frontend
#   3. Reverts backend CORS to the direct frontend URL
#   4. Removes the Front Door redirect URI from the Entra app registration
#   5. Deletes all Front Door resources (profile, endpoint, origins, routes)
#   6. Cleans up any orphaned Private Link connections
#   7. Verifies the frontend is directly accessible
#
# Usage:
#   cd infra/closed
#   bash ../scripts/remove_front_door.sh [--resource-group <rg-name>]
#
# Prerequisites:
#   - az login
#   - Terraform state must exist in infra/closed/ (for output values)
#     OR pass --resource-group explicitly
#
# After running this script, update the Terraform files to match:
#   - front_door.tf: comment out or delete all resources
#   - app_service.tf: set public_network_access_enabled = true, remove ip_restriction
#   - auth.tf: remove Front Door redirect URI
#   - outputs.tf: remove Front Door outputs
# Then run: terraform apply
###############################################################################
set -euo pipefail

# ── Parse arguments ─────────────────────────────────────────────────────────
RESOURCE_GROUP=""
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --resource-group|-g)
      RESOURCE_GROUP="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --help|-h)
      echo "Usage: bash remove_front_door.sh [--resource-group <rg>] [--dry-run]"
      echo ""
      echo "Options:"
      echo "  --resource-group, -g   Resource group name (auto-detected from Terraform state if omitted)"
      echo "  --dry-run              Show what would be done without making changes"
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      exit 1
      ;;
  esac
done

# ── Helper functions ────────────────────────────────────────────────────────
run_cmd() {
  if $DRY_RUN; then
    echo "  [DRY RUN] $*"
  else
    eval "$@"
  fi
}

echo "============================================================"
echo " Front Door Removal Script"
echo "============================================================"
echo ""

# ── Discover resource names ────────────────────────────────────────────────
if [[ -z "$RESOURCE_GROUP" ]]; then
  if command -v terraform &>/dev/null && [[ -f terraform.tfstate ]]; then
    RESOURCE_GROUP=$(terraform output -raw resource_group_name 2>/dev/null || true)
  fi
  if [[ -z "$RESOURCE_GROUP" ]]; then
    echo "ERROR: Could not determine resource group. Pass --resource-group or run from infra/closed/ with Terraform state."
    exit 1
  fi
fi

SUFFIX=$(echo "$RESOURCE_GROUP" | grep -oP '\d+$')
FRONTEND="app-frontend-procgen-dev-${SUFFIX}"
BACKEND="app-backend-procgen-dev-${SUFFIX}"
FD_PROFILE="fd-procgen-dev-${SUFFIX}"
FD_ENDPOINT="fde-procgen-dev-${SUFFIX}"

echo "Resource Group:    $RESOURCE_GROUP"
echo "Frontend App:      $FRONTEND"
echo "Backend App:       $BACKEND"
echo "Front Door Profile: $FD_PROFILE"
echo "Front Door Endpoint: $FD_ENDPOINT"
echo "Dry Run:           $DRY_RUN"
echo ""

# ── Verify Front Door exists ──────────────────────────────────────────────
echo "--- Checking Front Door profile exists..."
FD_EXISTS=$(az afd profile show \
  --resource-group "$RESOURCE_GROUP" \
  --profile-name "$FD_PROFILE" \
  --query "name" -o tsv 2>/dev/null || echo "")

if [[ -z "$FD_EXISTS" ]]; then
  echo "Front Door profile '$FD_PROFILE' not found. Nothing to remove."
  exit 0
fi

# Get the Front Door endpoint hostname for later cleanup
FD_HOSTNAME=$(az afd endpoint show \
  --resource-group "$RESOURCE_GROUP" \
  --profile-name "$FD_PROFILE" \
  --endpoint-name "$FD_ENDPOINT" \
  --query "hostName" -o tsv 2>/dev/null || echo "")

echo "Front Door hostname: ${FD_HOSTNAME:-unknown}"
echo ""

# ── Step 1: Re-enable public access on frontend ───────────────────────────
echo "=== Step 1/7: Re-enable public network access on frontend App Service ==="
run_cmd "az webapp update \
  --name '$FRONTEND' \
  --resource-group '$RESOURCE_GROUP' \
  --set publicNetworkAccess=Enabled"
echo ""

# ── Step 2: Remove Front Door IP restriction on frontend ──────────────────
echo "=== Step 2/7: Remove Front Door IP restriction from frontend ==="
# Get current access restrictions
RESTRICTION_EXISTS=$(az webapp config access-restriction show \
  --name "$FRONTEND" \
  --resource-group "$RESOURCE_GROUP" \
  --query "ipSecurityRestrictions[?name=='AllowFrontDoor'].name" -o tsv 2>/dev/null || echo "")

if [[ -n "$RESTRICTION_EXISTS" ]]; then
  run_cmd "az webapp config access-restriction remove \
    --name '$FRONTEND' \
    --resource-group '$RESOURCE_GROUP' \
    --rule-name 'AllowFrontDoor'"
  echo "  Removed AllowFrontDoor restriction."

  # Reset default action to Allow
  run_cmd "az webapp config access-restriction set \
    --name '$FRONTEND' \
    --resource-group '$RESOURCE_GROUP' \
    --default-action Allow"
  echo "  Reset default action to Allow."
else
  echo "  No AllowFrontDoor restriction found, skipping."
fi
echo ""

# ── Step 3: Revert backend CORS ──────────────────────────────────────────
echo "=== Step 3/7: Revert backend CORS to direct frontend URL ==="
FRONTEND_URL="https://${FRONTEND}.azurewebsites.net"

run_cmd "az webapp cors remove \
  --name '$BACKEND' \
  --resource-group '$RESOURCE_GROUP' \
  --allowed-origins 'https://${FD_HOSTNAME}' 2>/dev/null || true"

# Ensure the direct frontend URL is in CORS
run_cmd "az webapp cors add \
  --name '$BACKEND' \
  --resource-group '$RESOURCE_GROUP' \
  --allowed-origins '$FRONTEND_URL'"

# Update the CORS_ALLOWED_ORIGIN app setting
run_cmd "az webapp config appsettings set \
  --name '$BACKEND' \
  --resource-group '$RESOURCE_GROUP' \
  --settings CORS_ALLOWED_ORIGIN='$FRONTEND_URL' \
  --output none"
echo "  Backend CORS reverted to $FRONTEND_URL"
echo ""

# ── Step 4: Remove Front Door redirect URI from Entra app ────────────────
echo "=== Step 4/7: Remove Front Door redirect URI from Entra app registration ==="
if command -v terraform &>/dev/null && [[ -f terraform.tfstate ]]; then
  APP_ID=$(terraform output -raw entra_client_id 2>/dev/null || echo "")
else
  APP_ID=""
fi

if [[ -z "$APP_ID" ]]; then
  # Try to find it by display name pattern
  APP_ID=$(az ad app list \
    --display-name "procgen-web" \
    --query "[0].appId" -o tsv 2>/dev/null || echo "")
fi

if [[ -n "$APP_ID" ]]; then
  DIRECT_REDIRECT="https://${FRONTEND}.azurewebsites.net/"
  run_cmd "az ad app update --id '$APP_ID' \
    --set spa.redirectUris='[\"${DIRECT_REDIRECT}\"]'"
  echo "  Entra SPA redirect URIs set to: $DIRECT_REDIRECT"
else
  echo "  WARNING: Could not find Entra app registration. Manually remove the"
  echo "  Front Door redirect URI from Azure Portal → Entra ID → App registrations."
fi
echo ""

# ── Step 5: Delete Front Door resources ──────────────────────────────────
echo "=== Step 5/7: Delete Front Door resources ==="

# Delete routes first (they depend on origins/origin groups)
echo "  Deleting routes..."
for ROUTE in route-frontend route-backend-api; do
  ROUTE_EXISTS=$(az afd route show \
    --resource-group "$RESOURCE_GROUP" \
    --profile-name "$FD_PROFILE" \
    --endpoint-name "$FD_ENDPOINT" \
    --route-name "$ROUTE" \
    --query "name" -o tsv 2>/dev/null || echo "")
  if [[ -n "$ROUTE_EXISTS" ]]; then
    run_cmd "az afd route delete \
      --resource-group '$RESOURCE_GROUP' \
      --profile-name '$FD_PROFILE' \
      --endpoint-name '$FD_ENDPOINT' \
      --route-name '$ROUTE' --yes"
    echo "    Deleted route: $ROUTE"
  fi
done

# Delete origins
echo "  Deleting origins..."
for OG_ORIGIN in "og-frontend:origin-frontend" "og-backend:origin-backend"; do
  OG="${OG_ORIGIN%%:*}"
  ORIGIN="${OG_ORIGIN##*:}"
  ORIGIN_EXISTS=$(az afd origin show \
    --resource-group "$RESOURCE_GROUP" \
    --profile-name "$FD_PROFILE" \
    --origin-group-name "$OG" \
    --origin-name "$ORIGIN" \
    --query "name" -o tsv 2>/dev/null || echo "")
  if [[ -n "$ORIGIN_EXISTS" ]]; then
    run_cmd "az afd origin delete \
      --resource-group '$RESOURCE_GROUP' \
      --profile-name '$FD_PROFILE' \
      --origin-group-name '$OG' \
      --origin-name '$ORIGIN' --yes"
    echo "    Deleted origin: $OG/$ORIGIN"
  fi
done

# Delete origin groups
echo "  Deleting origin groups..."
for OG in og-frontend og-backend; do
  OG_EXISTS=$(az afd origin-group show \
    --resource-group "$RESOURCE_GROUP" \
    --profile-name "$FD_PROFILE" \
    --origin-group-name "$OG" \
    --query "name" -o tsv 2>/dev/null || echo "")
  if [[ -n "$OG_EXISTS" ]]; then
    run_cmd "az afd origin-group delete \
      --resource-group '$RESOURCE_GROUP' \
      --profile-name '$FD_PROFILE' \
      --origin-group-name '$OG' --yes"
    echo "    Deleted origin group: $OG"
  fi
done

# Delete endpoint
echo "  Deleting endpoint..."
ENDPOINT_EXISTS=$(az afd endpoint show \
  --resource-group "$RESOURCE_GROUP" \
  --profile-name "$FD_PROFILE" \
  --endpoint-name "$FD_ENDPOINT" \
  --query "name" -o tsv 2>/dev/null || echo "")
if [[ -n "$ENDPOINT_EXISTS" ]]; then
  run_cmd "az afd endpoint delete \
    --resource-group '$RESOURCE_GROUP' \
    --profile-name '$FD_PROFILE' \
    --endpoint-name '$FD_ENDPOINT' --yes"
  echo "    Deleted endpoint: $FD_ENDPOINT"
fi

# Delete profile
echo "  Deleting Front Door profile..."
run_cmd "az afd profile delete \
  --resource-group '$RESOURCE_GROUP' \
  --profile-name '$FD_PROFILE' --yes"
echo "    Deleted profile: $FD_PROFILE"
echo ""

# ── Step 6: Clean up orphaned Private Link connections ───────────────────
echo "=== Step 6/7: Clean up orphaned Private Link connections ==="
FD_PE_CONNECTIONS=$(az network private-endpoint-connection list \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FRONTEND" \
  --type Microsoft.Web/sites \
  --query "[?contains(properties.privateLinkServiceConnectionState.description || '', 'Front Door') || contains(name, 'cdn')].name" -o tsv 2>/dev/null || echo "")

if [[ -n "$FD_PE_CONNECTIONS" ]]; then
  while IFS= read -r CONN_NAME; do
    echo "  Removing PE connection: $CONN_NAME"
    run_cmd "az network private-endpoint-connection delete \
      --resource-group '$RESOURCE_GROUP' \
      --resource-name '$FRONTEND' \
      --type Microsoft.Web/sites \
      --name '$CONN_NAME' --yes"
  done <<< "$FD_PE_CONNECTIONS"
else
  echo "  No Front Door PE connections found. Clean."
fi
echo ""

# ── Step 7: Verify ──────────────────────────────────────────────────────
echo "=== Step 7/7: Verify frontend is directly accessible ==="
if ! $DRY_RUN; then
  echo "  Waiting 10 seconds for changes to propagate..."
  sleep 10

  HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "https://${FRONTEND}.azurewebsites.net" 2>/dev/null || echo "000")
  echo "  Frontend direct access: HTTP $HTTP_CODE"

  if [[ "$HTTP_CODE" == "200" ]]; then
    echo "  ✓ Frontend is accessible directly."
  elif [[ "$HTTP_CODE" == "403" ]]; then
    echo "  ✗ Frontend returned 403 — public access may not have propagated yet."
    echo "    Try again in a minute, or check: az webapp show --name $FRONTEND --resource-group $RESOURCE_GROUP --query publicNetworkAccess"
  else
    echo "  ⚠ Unexpected HTTP $HTTP_CODE. Check the App Service is running."
  fi

  BACKEND_CODE=$(curl -s -o /dev/null -w "%{http_code}" "https://${BACKEND}.azurewebsites.net/api/health" 2>/dev/null || echo "000")
  echo "  Backend health check: HTTP $BACKEND_CODE"
else
  echo "  [DRY RUN] Skipping verification."
fi

echo ""
echo "============================================================"
echo " Front Door removal complete."
echo ""
echo " IMPORTANT: Update Terraform files to match the new state:"
echo "   1. front_door.tf  — comment out or delete all resources"
echo "   2. app_service.tf — set public_network_access_enabled = true,"
echo "                       remove ip_restriction block"
echo "   3. auth.tf        — remove Front Door redirect URI"
echo "   4. outputs.tf     — remove Front Door outputs"
echo ""
echo " Then run: terraform apply"
echo "============================================================"
