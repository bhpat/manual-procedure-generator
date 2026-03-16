#!/usr/bin/env bash
###############################################################################
# assign_entra_permissions.sh
#
# FALLBACK SCRIPT — Only needed if the deployer lacks sufficient Entra ID
# privileges for Terraform to create Graph API role assignments and app role
# assignments directly (403 errors during `terraform apply`).
#
# In the default setup, auth.tf manages all Entra permissions automatically.
# Use this script only if you need to split duties — i.e. one person deploys
# Azure resources and a different privileged admin grants Entra permissions.
#
# Run with an account that has "Cloud Application Administrator" or
# "Privileged Role Administrator" in Entra ID.
#
# Usage:
#   cd infra/closed
#   bash ../scripts/assign_entra_permissions.sh
#
# Prerequisites:
#   - az login (with sufficient Entra privileges)
#   - Terraform state must exist in infra/closed/ (for output values)
###############################################################################
set -euo pipefail

echo "=== Gathering IDs from Terraform outputs and Azure CLI ==="

# Get backend App Service MSI principal ID
BACKEND_APP_NAME=$(terraform output -raw app_service_name)
RESOURCE_GROUP=$(terraform output -raw resource_group_name)

BACKEND_MSI_PRINCIPAL_ID=$(az webapp identity show \
  --name "$BACKEND_APP_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query principalId -o tsv)
echo "Backend MSI Principal ID: $BACKEND_MSI_PRINCIPAL_ID"

# Get Microsoft Graph service principal object ID
GRAPH_SP_OBJECT_ID=$(az ad sp show --id "00000003-0000-0000-c000-000000000000" \
  --query id -o tsv)
echo "Microsoft Graph SP Object ID: $GRAPH_SP_OBJECT_ID"

# Get the Entra app registration details
ENTRA_CLIENT_ID=$(terraform output -raw entra_client_id)
WEB_SP_OBJECT_ID=$(az ad sp show --id "$ENTRA_CLIENT_ID" --query id -o tsv)
echo "Web App SP Object ID: $WEB_SP_OBJECT_ID"

# Get deployer (current user) object ID
DEPLOYER_OBJECT_ID=$(az ad signed-in-user show --query id -o tsv)
echo "Deployer (you) Object ID: $DEPLOYER_OBJECT_ID"

# Get ProcGen-Admins group object ID
ADMINS_GROUP_OBJECT_ID=$(az ad group show --group "ProcGen-Admins" --query id -o tsv)
echo "ProcGen-Admins Group Object ID: $ADMINS_GROUP_OBJECT_ID"

# Fixed role/permission IDs (from Terraform)
GROUP_READ_ALL_ROLE="5b567255-7703-4780-807c-7be8301ae99b"
USER_READ_ALL_ROLE="df021288-bdef-4463-88db-98f22de89214"
ADMIN_APP_ROLE="a1b2c3d4-0001-4000-8000-000000000001"

echo ""
echo "=== 1/4: Grant backend MSI → Group.Read.All (Graph API) ==="
az rest --method POST \
  --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${BACKEND_MSI_PRINCIPAL_ID}/appRoleAssignments" \
  --headers "Content-Type=application/json" \
  --body "{
    \"principalId\": \"${BACKEND_MSI_PRINCIPAL_ID}\",
    \"resourceId\": \"${GRAPH_SP_OBJECT_ID}\",
    \"appRoleId\": \"${GROUP_READ_ALL_ROLE}\"
  }" && echo "✓ Group.Read.All granted" || echo "✗ Failed (may already exist or insufficient privileges)"

echo ""
echo "=== 2/4: Grant backend MSI → User.Read.All (Graph API) ==="
az rest --method POST \
  --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${BACKEND_MSI_PRINCIPAL_ID}/appRoleAssignments" \
  --headers "Content-Type=application/json" \
  --body "{
    \"principalId\": \"${BACKEND_MSI_PRINCIPAL_ID}\",
    \"resourceId\": \"${GRAPH_SP_OBJECT_ID}\",
    \"appRoleId\": \"${USER_READ_ALL_ROLE}\"
  }" && echo "✓ User.Read.All granted" || echo "✗ Failed (may already exist or insufficient privileges)"

echo ""
echo "=== 3/4: Assign Admin app role → deployer (you) ==="
az rest --method POST \
  --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${WEB_SP_OBJECT_ID}/appRoleAssignedTo" \
  --headers "Content-Type=application/json" \
  --body "{
    \"principalId\": \"${DEPLOYER_OBJECT_ID}\",
    \"resourceId\": \"${WEB_SP_OBJECT_ID}\",
    \"appRoleId\": \"${ADMIN_APP_ROLE}\"
  }" && echo "✓ Admin role assigned to you" || echo "✗ Failed (may already exist or insufficient privileges)"

echo ""
echo "=== 4/4: Assign Admin app role → ProcGen-Admins group ==="
az rest --method POST \
  --uri "https://graph.microsoft.com/v1.0/servicePrincipals/${WEB_SP_OBJECT_ID}/appRoleAssignedTo" \
  --headers "Content-Type=application/json" \
  --body "{
    \"principalId\": \"${ADMINS_GROUP_OBJECT_ID}\",
    \"resourceId\": \"${WEB_SP_OBJECT_ID}\",
    \"appRoleId\": \"${ADMIN_APP_ROLE}\"
  }" && echo "✓ Admin role assigned to ProcGen-Admins group" || echo "✗ Failed (may already exist or insufficient privileges)"

echo ""
echo "=== Done ==="
echo "If any steps failed with 403, ask a Global Admin or Privileged Role Administrator to run this script."

###############################################################################
# Entra Security Groups
###############################################################################

echo ""
echo "=== Creating Entra security groups ==="

# ProcGen-Admins
if az ad group show --group "ProcGen-Admins" &>/dev/null; then
  echo "✓ ProcGen-Admins already exists"
else
  az ad group create \
    --display-name "ProcGen-Admins" \
    --description "Procedure Generation — Admin users (all product access)" \
    --mail-nickname "procgen-admins" \
    && echo "✓ ProcGen-Admins created" || echo "✗ Failed to create ProcGen-Admins"
fi

# Add current user to ProcGen-Admins
az ad group member add --group "ProcGen-Admins" --member-id "$DEPLOYER_OBJECT_ID" 2>/dev/null \
  && echo "✓ Added you to ProcGen-Admins" || echo "  (you may already be a member)"

# ProcGen-Americas (test group)
if az ad group show --group "ProcGen-Americas" &>/dev/null; then
  echo "✓ ProcGen-Americas already exists"
else
  az ad group create \
    --display-name "ProcGen-Americas" \
    --description "Procedure Generation — Americas region access" \
    --mail-nickname "procgen-americas" \
    && echo "✓ ProcGen-Americas created" || echo "✗ Failed to create ProcGen-Americas"
fi

# ProcGen-China (test group)
if az ad group show --group "ProcGen-China" &>/dev/null; then
  echo "✓ ProcGen-China already exists"
else
  az ad group create \
    --display-name "ProcGen-China" \
    --description "Procedure Generation — China region access" \
    --mail-nickname "procgen-china" \
    && echo "✓ ProcGen-China created" || echo "✗ Failed to create ProcGen-China"
fi

echo ""
echo "=== Groups done ==="
