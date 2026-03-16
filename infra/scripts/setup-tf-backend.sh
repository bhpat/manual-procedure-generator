#!/usr/bin/env bash
###############################################################################
# setup-tf-backend.sh
#
# One-time bootstrap: creates an Azure Storage Account for Terraform remote
# state inside an EXISTING resource group. Extracts the numeric suffix from
# the resource group name and appends it to the storage account name.
#
# Usage:
#   bash infra/scripts/setup-tf-backend.sh [options]
#
# Options:
#   --resource-group RG      Resource group name (prompted if omitted)
#   --subscription-id ID     Azure subscription ID (prompted if omitted)
#   --environment ENV        State file key prefix (dev|prod, default: dev)
#   --variant VARIANT        Infrastructure variant (open|closed, default: open)
#   --migrate                Run terraform init -migrate-state after setup
#   --help                   Show this help message
#
# What it creates (inside the chosen resource group):
#   Storage Account:   sttfstate{project}{suffix}   (e.g. sttfstateprocgen61)
#   Container:         tfstate
#   Backend config:    infra/{variant}/env/{env}.backend.hcl
#
# State files are keyed per environment ({env}.terraform.tfstate) so a single
# storage account can hold state for dev, prod, etc.
###############################################################################
set -euo pipefail

# ── Colors ───────────────────────────────────────────────────────────────────
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m' # No Color

info()  { echo -e "${BOLD}→${NC} $*"; }
ok()    { echo -e "  ${GREEN}✓${NC} $*"; }
warn()  { echo -e "  ${YELLOW}⚠${NC} $*"; }
fail()  { echo -e "  ${RED}✗${NC} $*" >&2; }

# ── Defaults ─────────────────────────────────────────────────────────────────
RESOURCE_GROUP=""
SUBSCRIPTION_ID=""
MIGRATE=false
ENVIRONMENT="dev"
VARIANT="open"

# ── Parse arguments ──────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --resource-group)  RESOURCE_GROUP="$2";   shift 2 ;;
    --subscription-id) SUBSCRIPTION_ID="$2";  shift 2 ;;
    --environment)     ENVIRONMENT="$2";      shift 2 ;;
    --variant)         VARIANT="$2";          shift 2 ;;
    --migrate)         MIGRATE=true;          shift   ;;
    --help)
      sed -n '2,/^###/p' "$0" | head -n -1 | sed 's/^# \?//'
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

# ── Validate variant ────────────────────────────────────────────────────
if [[ "$VARIANT" != "open" && "$VARIANT" != "closed" ]]; then
  fail "--variant must be 'open' or 'closed' (got '${VARIANT}')"
  exit 1
fi

# ── Ensure Azure CLI login ──────────────────────────────────────────────────
info "Checking Azure CLI login..."
if ! az account show &>/dev/null; then
  warn "Not logged in. Launching 'az login'..."
  az login
fi
ok "Logged in as: $(az account show --query user.name -o tsv)"
echo ""

# ── Resolve subscription ────────────────────────────────────────────────────
if [[ -z "$SUBSCRIPTION_ID" ]]; then
  info "Available subscriptions:"
  echo ""
  az account list --query "[].{Name:name, Id:id, Default:isDefault}" -o table
  echo ""

  DEFAULT_SUB=$(az account show --query id -o tsv)
  read -rp "Enter subscription ID [${DEFAULT_SUB}]: " SUBSCRIPTION_ID
  SUBSCRIPTION_ID="${SUBSCRIPTION_ID:-$DEFAULT_SUB}"
fi

info "Setting subscription..."
az account set --subscription "$SUBSCRIPTION_ID"
ACCOUNT_NAME=$(az account show --query name -o tsv)
ok "Subscription: ${ACCOUNT_NAME} (${SUBSCRIPTION_ID})"
echo ""

# ── Resolve resource group ──────────────────────────────────────────────────
if [[ -z "$RESOURCE_GROUP" ]]; then
  info "Resource groups in this subscription:"
  echo ""
  az group list --query "[].{Name:name, Location:location}" -o table
  echo ""

  read -rp "Enter the resource group to use: " RESOURCE_GROUP
  if [[ -z "$RESOURCE_GROUP" ]]; then
    fail "Resource group is required."
    exit 1
  fi
fi

# Validate the resource group exists
if ! az group show --name "$RESOURCE_GROUP" &>/dev/null; then
  fail "Resource group '${RESOURCE_GROUP}' not found."
  exit 1
fi

RG_LOCATION=$(az group show --name "$RESOURCE_GROUP" --query location -o tsv)
ok "Resource group: ${RESOURCE_GROUP} (${RG_LOCATION})"
echo ""

# ── Extract suffix from resource group name ──────────────────────────────────
# Expects names like rg-procgen-dev-42 → suffix=42, project=procgen
SUFFIX=$(echo "$RESOURCE_GROUP" | grep -oE '[0-9]+$' || true)
if [[ -z "$SUFFIX" ]]; then
  fail "Could not extract numeric suffix from '${RESOURCE_GROUP}'."
  fail "Expected a name like 'rg-procgen-dev-<suffix>'."
  exit 1
fi

# Extract project name: strip "rg-" prefix, strip "-{env}-{suffix}" suffix
PROJECT_NAME=$(echo "$RESOURCE_GROUP" | sed 's/^rg-//' | sed "s/-[^-]*-${SUFFIX}$//")
SANITIZED_PROJECT=$(echo "$PROJECT_NAME" | tr -d '-')

# ── Derived names ────────────────────────────────────────────────────────────
STORAGE_ACCOUNT="sttfstate${SANITIZED_PROJECT}${SUFFIX}"
CONTAINER_NAME="tfstate"

echo "╔══════════════════════════════════════════════════════════════╗"
echo "║  Terraform Remote Backend Setup                             ║"
echo "╠══════════════════════════════════════════════════════════════╣"
printf "║  %-58s ║\n" "Subscription:    ${SUBSCRIPTION_ID}"
printf "║  %-58s ║\n" "Resource Group:  ${RESOURCE_GROUP}"
printf "║  %-58s ║\n" "Storage Account: ${STORAGE_ACCOUNT}"
printf "║  %-58s ║\n" "Container:       ${CONTAINER_NAME}"
printf "║  %-58s ║\n" "Location:        ${RG_LOCATION}"
printf "║  %-58s ║\n" "Environment:     ${ENVIRONMENT}"
printf "║  %-58s ║\n" "Variant:         ${VARIANT}"
printf "║  %-58s ║\n" "State key:       ${ENVIRONMENT}.terraform.tfstate"
echo "╚══════════════════════════════════════════════════════════════╝"
echo ""

read -rp "Proceed? [Y/n] " CONFIRM
CONFIRM="${CONFIRM:-Y}"
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi
echo ""

# ── Create storage account ───────────────────────────────────────────────────
info "Creating storage account '${STORAGE_ACCOUNT}'..."
echo "  (this may take 30-60 seconds)"
SA_RESULT=$(az storage account create \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$RG_LOCATION" \
  --sku Standard_LRS \
  --kind StorageV2 \
  --allow-blob-public-access false \
  --min-tls-version TLS1_2 \
  --allow-shared-key-access false \
  --https-only true \
  -o json)
SA_STATE=$(echo "$SA_RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin)['provisioningState'])" 2>/dev/null || echo "Unknown")
ok "Storage account '${STORAGE_ACCOUNT}' — ${SA_STATE}"
echo "  Shared key access: disabled (Entra ID only)"
echo ""

# ── Create blob container ────────────────────────────────────────────────────
info "Creating container '${CONTAINER_NAME}'..."
if CONTAINER_RESULT=$(az storage container create \
  --name "$CONTAINER_NAME" \
  --account-name "$STORAGE_ACCOUNT" \
  --auth-mode login \
  -o json 2>&1); then
  CREATED=$(echo "$CONTAINER_RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('created', True))" 2>/dev/null || echo "true")
  if [[ "$CREATED" == "True" || "$CREATED" == "true" ]]; then
    ok "Container '${CONTAINER_NAME}' created"
  else
    warn "Container '${CONTAINER_NAME}' already exists (skipped)"
  fi
else
  if echo "$CONTAINER_RESULT" | grep -qi "already exists"; then
    warn "Container '${CONTAINER_NAME}' already exists (skipped)"
  else
    fail "Failed to create container: $CONTAINER_RESULT"
    exit 1
  fi
fi
echo ""

# ── Grant RBAC to current user ───────────────────────────────────────────────
info "Granting Storage Blob Data Contributor to current user..."
CURRENT_USER_OID=$(az ad signed-in-user show --query id -o tsv)
CURRENT_USER_UPN=$(az ad signed-in-user show --query userPrincipalName -o tsv 2>/dev/null || echo "$CURRENT_USER_OID")
echo "  User: ${CURRENT_USER_UPN} (${CURRENT_USER_OID})"

STORAGE_SCOPE=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query id -o tsv)

if ROLE_RESULT=$(az role assignment create \
  --role "Storage Blob Data Contributor" \
  --assignee "$CURRENT_USER_OID" \
  --scope "$STORAGE_SCOPE" \
  -o json 2>&1); then
  ok "Role 'Storage Blob Data Contributor' assigned"
else
  if echo "$ROLE_RESULT" | grep -qi "already exists\|conflict"; then
    warn "Role assignment already exists (skipped)"
  else
    fail "Failed to assign role: $ROLE_RESULT"
    exit 1
  fi
fi
echo ""

# ── Generate backend config file ─────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKEND_HCL="${SCRIPT_DIR}/../${VARIANT}/env/${ENVIRONMENT}.backend.hcl"

# Ensure the env/ directory exists
mkdir -p "$(dirname "$BACKEND_HCL")"

info "Writing backend config to ${VARIANT}/env/${ENVIRONMENT}.backend.hcl..."
cat > "$BACKEND_HCL" <<EOF
# Terraform backend config — ${ENVIRONMENT} environment
# Generated by setup-tf-backend.sh on $(date -u +"%Y-%m-%d %H:%M UTC")
# Usage: terraform init -backend-config="env/${ENVIRONMENT}.backend.hcl"
resource_group_name  = "${RESOURCE_GROUP}"
storage_account_name = "${STORAGE_ACCOUNT}"
container_name       = "${CONTAINER_NAME}"
key                  = "${ENVIRONMENT}.terraform.tfstate"
use_azuread_auth     = true
EOF
ok "${VARIANT}/env/${ENVIRONMENT}.backend.hcl written"
echo ""

# ── Done ─────────────────────────────────────────────────────────────────────
echo -e "${GREEN}${BOLD}✓ Backend storage ready.${NC}"
echo ""
echo "  RBAC role assignments may take 1-2 minutes to propagate."
echo "  If 'terraform init' fails with a 403, wait and retry."
echo ""

# ── Migrate existing local state (optional) ──────────────────────────────────
if [[ "$MIGRATE" == true ]]; then
  info "Waiting 30s for RBAC propagation..."
  sleep 30

  INFRA_DIR="$(cd "$(dirname "$0")/../${VARIANT}" && pwd)"
  info "Running terraform init -migrate-state in $INFRA_DIR ..."
  cd "$INFRA_DIR"

  terraform init -migrate-state \
    -backend-config="env/${ENVIRONMENT}.backend.hcl"

  echo ""
  echo -e "${GREEN}${BOLD}✓ State migration complete.${NC}"
  echo "  Local state can be deleted:"
  echo "    rm ${INFRA_DIR}/terraform.tfstate ${INFRA_DIR}/terraform.tfstate.backup"
else
  echo "── Next steps ──────────────────────────────────────────────────"
  echo ""
  echo "  cd infra/${VARIANT}"
  echo ""
  echo "  # First time (or migrating from local state):"
  echo "  terraform init -migrate-state -backend-config=\"env/${ENVIRONMENT}.backend.hcl\""
  echo ""
  echo "  # Subsequent runs:"
  echo "  terraform init -backend-config=\"env/${ENVIRONMENT}.backend.hcl\""
  echo ""
  echo "  terraform plan  -var-file=\"env/${ENVIRONMENT}.tfvars\""
  echo "  terraform apply -var-file=\"env/${ENVIRONMENT}.tfvars\""
  echo ""
fi
