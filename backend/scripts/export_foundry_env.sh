#!/usr/bin/env bash
set -euo pipefail

RESOURCE_GROUP=""
WEBAPP_NAME="${WEBAPP_NAME:-}"
SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-}"

usage() {
  echo "Usage: bash copilot/scripts/export_foundry_env.sh --resource-group <name> [--webapp-name <name>] [--subscription-id <id>]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --resource-group)
      RESOURCE_GROUP="$2"; shift 2 ;;
    --webapp-name)
      WEBAPP_NAME="$2"; shift 2 ;;
    --subscription-id)
      SUBSCRIPTION_ID="$2"; shift 2 ;;
    -h|--help)
      usage
      exit 0 ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1 ;;
  esac
done

if [[ -z "$RESOURCE_GROUP" ]]; then
  echo "Missing required --resource-group." >&2
  usage
  exit 1
fi

if ! command -v az >/dev/null 2>&1; then
  echo "Azure CLI (az) not found in PATH." >&2
  exit 1
fi

if [[ -z "$SUBSCRIPTION_ID" ]]; then
  SUBSCRIPTION_ID="$(az account show --query id -o tsv 2>/dev/null || true)"
fi

if [[ -z "$SUBSCRIPTION_ID" ]]; then
  echo "Unable to resolve subscription. Run 'az login' and optionally pass --subscription-id." >&2
  exit 1
fi

azq() {
  az "$@" --subscription "$SUBSCRIPTION_ID"
}

if [[ -z "$WEBAPP_NAME" ]]; then
  WEBAPP_NAME="$(azq webapp list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'app-')].name | [0]" -o tsv)"
fi

if [[ -z "$WEBAPP_NAME" ]]; then
  echo "Could not determine App Service name in resource group '$RESOURCE_GROUP'. Pass --webapp-name." >&2
  exit 1
fi

get_setting() {
  local key="$1"
  azq webapp config appsettings list \
    --resource-group "$RESOURCE_GROUP" \
    --name "$WEBAPP_NAME" \
    --query "[?name=='${key}'].value | [0]" \
    -o tsv
}

APP_SERVICE_URL="$(azq webapp show -g "$RESOURCE_GROUP" -n "$WEBAPP_NAME" --query "defaultHostName" -o tsv)"
AZURE_AI_PROJECT_ENDPOINT="$(get_setting AZURE_AI_PROJECT_ENDPOINT)"
MODEL_DEPLOYMENT_NAME="$(get_setting MODEL_DEPLOYMENT_NAME)"
AZURE_AI_AGENT_ID="$(get_setting AZURE_AI_AGENT_ID)"
MICROSOFT_APP_ID="$(get_setting MICROSOFT_APP_ID)"
AZURE_STORAGE_ACCOUNT_NAME="$(get_setting AZURE_STORAGE_ACCOUNT_NAME)"
AZURE_STORAGE_BLOB_ENDPOINT="$(get_setting AZURE_STORAGE_BLOB_ENDPOINT)"
AZURE_OPENAI_ENDPOINT="$(get_setting AZURE_OPENAI_ENDPOINT)"
AZURE_AI_SERVICES_ENDPOINT="$(get_setting AZURE_AI_SERVICES_ENDPOINT)"

if [[ -z "$AZURE_STORAGE_BLOB_ENDPOINT" && -n "$AZURE_STORAGE_ACCOUNT_NAME" ]]; then
  AZURE_STORAGE_BLOB_ENDPOINT="https://${AZURE_STORAGE_ACCOUNT_NAME}.blob.core.windows.net"
fi

# Discover live Foundry project name from resource group (preferred over stale app settings).
DISCOVERED_FOUNDRY_PROJECT_NAME="$(azq resource list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'aiproj-')].name | [0]" -o tsv)"
AZURE_AI_AGENTS_ENDPOINT=""
AZURE_AI_PROJECT_CONNECTION_STRING=""

if [[ -n "$DISCOVERED_FOUNDRY_PROJECT_NAME" ]]; then
  PROJECT_RESOURCE_ID="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${RESOURCE_GROUP}/providers/Microsoft.MachineLearningServices/workspaces/${DISCOVERED_FOUNDRY_PROJECT_NAME}"
  AZURE_AI_AGENTS_ENDPOINT="$(azq resource show --ids "$PROJECT_RESOURCE_ID" --query "properties.agentsEndpointUri" -o tsv 2>/dev/null || true)"
fi

# If AI Services endpoint wasn't in app settings, discover it from AIServices account.
if [[ -z "$AZURE_AI_SERVICES_ENDPOINT" ]]; then
  AZURE_AI_SERVICES_ENDPOINT="$(azq cognitiveservices account list -g "$RESOURCE_GROUP" --query "[?kind=='AIServices'].properties.endpoint | [0]" -o tsv)"
fi

# Build endpoint from discovered live resources when possible.
if [[ -n "$DISCOVERED_FOUNDRY_PROJECT_NAME" && -n "$AZURE_AI_SERVICES_ENDPOINT" ]]; then
  AZURE_AI_PROJECT_ENDPOINT="${AZURE_AI_SERVICES_ENDPOINT%/}/api/projects/${DISCOVERED_FOUNDRY_PROJECT_NAME}"
fi

if [[ -n "$DISCOVERED_FOUNDRY_PROJECT_NAME" ]]; then
  PROJECT_HOST=""
  if [[ -n "$AZURE_AI_AGENTS_ENDPOINT" ]]; then
    PROJECT_HOST="${AZURE_AI_AGENTS_ENDPOINT#https://}"
    PROJECT_HOST="${PROJECT_HOST%%/*}"
  fi
  if [[ -n "$PROJECT_HOST" ]]; then
    AZURE_AI_PROJECT_CONNECTION_STRING="${PROJECT_HOST};${SUBSCRIPTION_ID};${RESOURCE_GROUP};${DISCOVERED_FOUNDRY_PROJECT_NAME}"
  fi
fi

FOUNDRY_PROJECT_NAME=""
if [[ -n "$AZURE_AI_PROJECT_ENDPOINT" ]]; then
  FOUNDRY_PROJECT_NAME="${AZURE_AI_PROJECT_ENDPOINT##*/}"
fi
if [[ -z "$FOUNDRY_PROJECT_NAME" && -n "$DISCOVERED_FOUNDRY_PROJECT_NAME" ]]; then
  FOUNDRY_PROJECT_NAME="$DISCOVERED_FOUNDRY_PROJECT_NAME"
fi

# Discover additional storage accounts (VI + diagnostics) by naming convention.
VI_STORAGE_ACCOUNT_NAME="$(azq storage account list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'stvi')].name | [0]" -o tsv 2>/dev/null || true)"
DIAG_STORAGE_ACCOUNT_NAME="$(azq storage account list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'stdiag')].name | [0]" -o tsv 2>/dev/null || true)"

# Output only export statements so callers can eval safely.
printf 'export AZURE_SUBSCRIPTION_ID=%q\n' "$SUBSCRIPTION_ID"
printf 'export RESOURCE_GROUP=%q\n' "$RESOURCE_GROUP"
printf 'export WEBAPP_NAME=%q\n' "$WEBAPP_NAME"
printf 'export APP_SERVICE_NAME=%q\n' "$WEBAPP_NAME"
printf 'export APP_SERVICE_URL=%q\n' "https://${APP_SERVICE_URL}"
printf 'export AZURE_AI_PROJECT_ENDPOINT=%q\n' "$AZURE_AI_PROJECT_ENDPOINT"
printf 'export AZURE_AI_AGENTS_ENDPOINT=%q\n' "$AZURE_AI_AGENTS_ENDPOINT"
printf 'export AZURE_AI_PROJECT_CONNECTION_STRING=%q\n' "$AZURE_AI_PROJECT_CONNECTION_STRING"
printf 'export MODEL_DEPLOYMENT_NAME=%q\n' "$MODEL_DEPLOYMENT_NAME"
printf 'export AZURE_AI_AGENT_ID=%q\n' "$AZURE_AI_AGENT_ID"
printf 'export FOUNDRY_PROJECT_NAME=%q\n' "$FOUNDRY_PROJECT_NAME"
printf 'export MICROSOFT_APP_ID=%q\n' "$MICROSOFT_APP_ID"
printf 'export AZURE_STORAGE_ACCOUNT_NAME=%q\n' "$AZURE_STORAGE_ACCOUNT_NAME"
printf 'export AZURE_STORAGE_BLOB_ENDPOINT=%q\n' "$AZURE_STORAGE_BLOB_ENDPOINT"
printf 'export VI_STORAGE_ACCOUNT_NAME=%q\n' "$VI_STORAGE_ACCOUNT_NAME"
printf 'export DIAG_STORAGE_ACCOUNT_NAME=%q\n' "$DIAG_STORAGE_ACCOUNT_NAME"
printf 'export AZURE_OPENAI_ENDPOINT=%q\n' "$AZURE_OPENAI_ENDPOINT"
printf 'export AZURE_AI_SERVICES_ENDPOINT=%q\n' "$AZURE_AI_SERVICES_ENDPOINT"
