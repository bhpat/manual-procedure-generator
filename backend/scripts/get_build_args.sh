#!/usr/bin/env bash
# get_build_args.sh — Discover build arguments for all Docker images from Azure resources.
#
# Usage:
#   bash backend/scripts/get_build_args.sh --resource-group <rg-name>
#
# Discovers ACR, App Service, Entra App Registration, and admin group details
# from the given resource group, then prints the az acr build commands for
# each image (backend, frontend, copilot, pipeline).

set -euo pipefail

# ── Parse arguments ─────────────────────────────────────────────────────────
RG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --resource-group|-g) RG="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$RG" ]]; then
  echo "Usage: $0 --resource-group <resource-group-name>" >&2
  exit 1
fi

echo "=== Discovering resources in resource group: $RG ==="
echo ""

# ── 1. ACR ──────────────────────────────────────────────────────────────────
ACR_NAME=$(az acr list --resource-group "$RG" --query "[0].name" -o tsv 2>/dev/null || true)
if [[ -z "$ACR_NAME" ]]; then
  echo "ERROR: No ACR found in resource group $RG" >&2
  exit 1
fi
ACR_LOGIN_SERVER=$(az acr show --name "$ACR_NAME" --query "loginServer" -o tsv)
echo "ACR:          $ACR_NAME ($ACR_LOGIN_SERVER)"

# ── 2. App Services ────────────────────────────────────────────────────────
BACKEND_APP=$(az webapp list --resource-group "$RG" --query "[?contains(name,'backend')].name" -o tsv | head -1)
FRONTEND_APP=$(az webapp list --resource-group "$RG" --query "[?contains(name,'frontend')].name" -o tsv | head -1)
COPILOT_APP=$(az webapp list --resource-group "$RG" --query "[?contains(name,'copilot')].name" -o tsv | head -1)

BACKEND_URL=""
if [[ -n "$BACKEND_APP" ]]; then
  BACKEND_HOSTNAME=$(az webapp show --name "$BACKEND_APP" --resource-group "$RG" --query "defaultHostName" -o tsv)
  BACKEND_URL="https://$BACKEND_HOSTNAME"
  echo "Backend:      $BACKEND_APP ($BACKEND_URL)"
else
  echo "WARNING: No backend App Service found" >&2
fi

if [[ -n "$FRONTEND_APP" ]]; then
  FRONTEND_HOSTNAME=$(az webapp show --name "$FRONTEND_APP" --resource-group "$RG" --query "defaultHostName" -o tsv)
  echo "Frontend:     $FRONTEND_APP (https://$FRONTEND_HOSTNAME)"
else
  echo "WARNING: No frontend App Service found" >&2
fi

COPILOT_HOSTNAME=""
BOT_APP_ID=""
if [[ -n "$COPILOT_APP" ]]; then
  COPILOT_HOSTNAME=$(az webapp show --name "$COPILOT_APP" --resource-group "$RG" --query "defaultHostName" -o tsv)
  BOT_APP_ID=$(az webapp config appsettings list --name "$COPILOT_APP" --resource-group "$RG" \
    --query "[?name=='MICROSOFT_APP_ID'].value | [0]" -o tsv 2>/dev/null || true)
  echo "Copilot:      $COPILOT_APP ($COPILOT_HOSTNAME)"
  echo "Bot App ID:   ${BOT_APP_ID:-<not found>}"
else
  echo "WARNING: No copilot App Service found" >&2
fi

# ── 3. Entra ID (from backend app settings) ────────────────────────────────
TENANT_ID=$(az account show --query "tenantId" -o tsv)
echo "Tenant ID:    $TENANT_ID"

ENTRA_CLIENT_ID=""
ENTRA_API_SCOPE=""
ADMIN_GROUP_ID=""

if [[ -n "$BACKEND_APP" ]]; then
  # Read app settings from the backend to get Entra config
  ENTRA_CLIENT_ID=$(az webapp config appsettings list --name "$BACKEND_APP" --resource-group "$RG" \
    --query "[?name=='ENTRA_CLIENT_ID'].value | [0]" -o tsv 2>/dev/null || true)
  ADMIN_GROUP_ID=$(az webapp config appsettings list --name "$BACKEND_APP" --resource-group "$RG" \
    --query "[?name=='ADMIN_GROUP_ID'].value | [0]" -o tsv 2>/dev/null || true)

  # Derive API scope from client ID — look for identifier URI in app registration
  if [[ -n "$ENTRA_CLIENT_ID" ]]; then
    # Try to find the app registration's identifier URI
    IDENTIFIER_URI=$(az ad app show --id "$ENTRA_CLIENT_ID" --query "identifierUris[0]" -o tsv 2>/dev/null || true)
    if [[ -n "$IDENTIFIER_URI" ]]; then
      ENTRA_API_SCOPE="${IDENTIFIER_URI}/access_as_user"
    fi
  fi
fi

echo "Client ID:    ${ENTRA_CLIENT_ID:-<not found>}"
echo "API Scope:    ${ENTRA_API_SCOPE:-<not found>}"
echo "Admin Group:  ${ADMIN_GROUP_ID:-<not found>}"

# ── 4. Print build commands ─────────────────────────────────────────────────
echo ""
echo "================================================================"
echo "  Docker Image Build Commands (az acr build)"
echo "================================================================"
echo ""

echo "# 1. Backend"
echo "az acr build --registry $ACR_NAME --image procgen-backend:latest ./backend"
echo ""

echo "# 2. Frontend"
FRONTEND_BUILD_ARGS=""
FRONTEND_BUILD_ARGS+=" --build-arg VITE_API_BASE_URL=$BACKEND_URL"
[[ -n "$ENTRA_CLIENT_ID" ]] && FRONTEND_BUILD_ARGS+=" --build-arg VITE_ENTRA_CLIENT_ID=$ENTRA_CLIENT_ID"
[[ -n "$TENANT_ID" ]] && FRONTEND_BUILD_ARGS+=" --build-arg VITE_ENTRA_TENANT_ID=$TENANT_ID"
[[ -n "$ENTRA_API_SCOPE" ]] && FRONTEND_BUILD_ARGS+=" --build-arg VITE_ENTRA_API_SCOPE=$ENTRA_API_SCOPE"
[[ -n "$ADMIN_GROUP_ID" ]] && FRONTEND_BUILD_ARGS+=" --build-arg VITE_ADMIN_GROUP_ID=$ADMIN_GROUP_ID"
echo "az acr build --registry $ACR_NAME --image procgen-frontend:latest$FRONTEND_BUILD_ARGS ./frontend"
echo ""

echo "# 3. Copilot (Teams Bot)"
echo "az acr build --registry $ACR_NAME --image procgen-copilot:latest ./copilot"
echo ""

echo "# 4. Pipeline"
echo "az acr build --registry $ACR_NAME --image procgen-pipeline:latest ./pipeline"
echo ""

echo "================================================================"
echo "  To rebuild all images, copy and run the commands above."
echo "  Run from the repo root: $(cd "$(dirname "$0")/../.." && pwd)"
echo "================================================================"

# ── 5. Teams App Package ───────────────────────────────────────────────────
echo ""
echo "================================================================"
echo "  Teams App Package"
echo "================================================================"
echo ""

if [[ -n "$COPILOT_HOSTNAME" && -n "$BOT_APP_ID" ]]; then
  echo "source .venv-wsl/bin/activate"
  echo "python copilot/teams_package/build-teams-package.py \\"
  echo "  --bot-domain \"$COPILOT_HOSTNAME\" \\"
  echo "  --bot-id \"$BOT_APP_ID\""
else
  echo "# Could not discover bot domain or app ID. Provide them manually:"
  echo "# source .venv-wsl/bin/activate"
  echo "# python copilot/teams_package/build-teams-package.py \\"
  echo "#   --bot-domain <copilot-app-hostname> \\"
  echo "#   --bot-id <bot-managed-identity-client-id>"
fi
echo ""
echo "# Output: artifacts/teams-packages/manual-procedure-generator.zip"
