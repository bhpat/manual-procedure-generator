#!/usr/bin/env bash
###############################################################################
# post-create.sh — Runs after the dev container is built.
#
# Installs frontend npm dependencies, sets up Python virtual environments,
# and performs first-time configuration.
###############################################################################
set -euo pipefail

echo "=== Post-create setup starting ==="

# ── Frontend: install npm dependencies ─────────────────────────────────────
echo "--- Installing frontend npm dependencies..."
cd /workspaces/coherent-video-guide/frontend
npm install
cd /workspaces/coherent-video-guide

# ── Terraform: initialize closed infra (plugins only, no backend) ─────────
echo "--- Initializing Terraform plugins..."
if [[ -d infra/closed ]]; then
  cd infra/closed
  terraform init -backend=false 2>/dev/null || echo "  (Terraform init skipped — configure backend/vars first)"
  cd /workspaces/coherent-video-guide
fi

# ── Git config: set safe directory ─────────────────────────────────────────
git config --global --add safe.directory /workspaces/coherent-video-guide

# ── Create .env templates if they don't exist ─────────────────────────────
create_env_template() {
  local dir="$1"
  local envfile="$dir/.env"
  if [[ ! -f "$envfile" ]]; then
    echo "--- Creating $envfile template..."
    cat > "$envfile" << 'ENVEOF'
# Local development environment variables
# Fill in values from your Azure deployment, or run:
#   source <(bash backend/scripts/export_foundry_env.sh --resource-group <your-rg>)

AZURE_STORAGE_ACCOUNT_NAME=
AZURE_STORAGE_BLOB_ENDPOINT=
ENTRA_CLIENT_ID=
ENTRA_TENANT_ID=
ENVEOF
  fi
}

create_env_template "backend"
create_env_template "copilot"

# ── Verify tool versions ──────────────────────────────────────────────────
echo ""
echo "=== Development environment ready ==="
echo ""
echo "Tool versions:"
echo "  Python:    $(python --version 2>&1)"
echo "  Node.js:   $(node --version 2>&1)"
echo "  npm:       $(npm --version 2>&1)"
echo "  Terraform: $(terraform version -json 2>/dev/null | jq -r '.terraform_version' 2>/dev/null || terraform --version 2>&1 | head -1)"
echo "  Azure CLI: $(az version --query '"azure-cli"' -o tsv 2>/dev/null || echo 'not logged in yet')"
echo "  ffmpeg:    $(ffmpeg -version 2>&1 | head -1)"
echo "  GitHub CLI: $(gh --version 2>&1 | head -1)"
echo "  Docker:    $(docker --version 2>&1)"
echo ""
echo "Next steps:"
echo "  1. Run 'az login' to authenticate with Azure"
echo "  2. Fill in .env files in backend/ and copilot/"
echo "  3. See .devcontainer/SETUP.md for full instructions"
echo ""
