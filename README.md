# Procedure Generation

Generate step-by-step work instructions from product build videos. Engineers upload a video via a Microsoft Teams agent, which is then processed and viewable as a segmented procedure on a web application.

## Prerequisites

- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) — logged in with `az login`
- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.5.0
- [Python](https://www.python.org/downloads/) 3.12+
- [Bot Framework Emulator](https://github.com/microsoft/BotFramework-Emulator/releases) — for local bot testing (Windows GUI app)
- [Docker](https://www.docker.com/products/docker-desktop/) — optional, for containerized deployment
- An Azure subscription

<details>
<summary><strong>Install commands (WSL / Ubuntu)</strong></summary>

```bash
# Azure CLI
curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash

# Terraform
sudo apt-get update && sudo apt-get install -y gnupg software-properties-common
wget -O- https://apt.releases.hashicorp.com/gpg | gpg --dearmor | sudo tee /usr/share/keyrings/hashicorp-archive-keyring.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update && sudo apt-get install -y terraform

# Python 3.12
sudo add-apt-repository -y ppa:deadsnakes/ppa
sudo apt-get update && sudo apt-get install -y python3.12 python3.12-venv python3.12-dev

# ffmpeg (required for pipeline video segmentation)
sudo apt-get install -y ffmpeg

# yt-dlp (optional — for downloading sample videos)
pip install yt-dlp

# Login to Azure
az login
```

</details>

<details>
<summary><strong>Install commands (PowerShell / Windows)</strong></summary>

```powershell
# Azure CLI
winget install --id Microsoft.AzureCLI -e

# Terraform
winget install --id Hashicorp.Terraform -e

# Python 3.12
winget install --id Python.Python.3.12 -e

# ffmpeg (via winget or scoop)
winget install --id Gyan.FFmpeg -e
# or: scoop install ffmpeg

# yt-dlp (optional — for downloading sample videos)
pip install yt-dlp

# Bot Framework Emulator (Windows GUI)
winget install --id Microsoft.BotFrameworkEmulator -e

# Login to Azure
az login
```

</details>

### Optional (for sample video preparation)

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) — download sample videos (`pip install yt-dlp`)
- [ffmpeg](https://ffmpeg.org/download.html) — required by the pipeline for video segmentation; also useful for trimming test clips

## Project Structure

```
coherent-video-guide/
├── .devcontainer/         # Dev container config for Codespaces / VS Code Remote
│   ├── devcontainer.json  # Container definition + VS Code extensions
│   ├── Dockerfile         # Dev image (Python 3.12, Node 20, Azure CLI, ffmpeg, Terraform)
│   └── post-create.sh     # Post-create setup script (venv, pip install, npm install)
├── .github/
│   ├── copilot-instructions.md  # GitHub Copilot project context
│   └── workflows/               # CI/CD pipelines
│       ├── build-teams-package.yml  # Build Teams app zip artifact
│       ├── deploy-backend.yml       # Build + deploy backend container
│       ├── deploy-bot.yml           # Build + deploy copilot bot container
│       ├── deploy-frontend.yml      # Build + deploy frontend container
│       └── deploy-pipeline.yml      # Build + deploy pipeline container
├── architecture/          # Architecture docs, PRD, and decision records
│   ├── architecture-closed.md     # Closed (private networking) architecture
│   ├── architecture-open.md       # Open (public) architecture
│   ├── prd.md                     # Product Requirements Document
│   ├── video-processing-pipeline.md # Pipeline design doc
│   ├── decisions/                 # Architecture Decision Records (ADRs)
│   └── images/                    # Diagrams and reference images
├── artifacts/             # Build outputs (git-ignored)
│   └── teams-packages/   # Generated Teams app zips
├── backend/               # Python backend REST API
│   ├── app.py             # aiohttp web server (REST API + clip proxy + admin + pipeline triggers)
│   ├── auth_middleware.py  # Entra ID JWT validation middleware (PyJWT)
│   ├── access_control.py  # Entra group-based access control (Cosmos DB-backed)
│   ├── storage_client.py  # Shared BlobServiceClient factory (single credential lifecycle)
│   ├── procedure_repository.py # API data layer — reads procedures from blob metadata
│   ├── config.py          # Environment variable configuration
│   ├── requirements.txt   # Python dependencies (no bot/AI SDK)
│   ├── Dockerfile         # Container image for deployment
│   └── scripts/           # Helper & diagnostic scripts
│       ├── export_foundry_env.sh   # Export discovered Azure values as shell env vars
│       ├── get_build_args.sh       # Discover ACR/Entra/bot values and print build commands
│       ├── diagnose_vi.py          # Diagnose Video Indexer connectivity
│       ├── inspect_manifests.py    # Inspect indexing-job manifests in blob storage
│       ├── migrate_containers.py   # Migrate blob containers between storage accounts
│       └── test_vi_api.py          # Test Video Indexer API call patterns
├── copilot/               # Teams copilot bot service (fully decoupled from backend)
│   ├── app.py             # aiohttp web server (/api/messages only)
│   ├── bot.py             # Teams bot conversation handler
│   ├── video_validator.py # Video format & codec validation (pure Python, no ffmpeg)
│   ├── agent_helper.py    # AI Foundry Agent lifecycle & tool execution
│   ├── storage_helper.py  # Blob Storage upload (MSI auth)
│   ├── storage_client.py  # Shared BlobServiceClient factory (copy of backend)
│   ├── config.py          # Environment variable configuration (copy of backend)
│   ├── requirements.txt   # Python dependencies (bot + AI SDKs, no auth/cosmos)
│   ├── Dockerfile         # Container image for deployment
│   └── teams_package/     # Teams app manifest + icons
│       ├── build-teams-package.py # Build Teams package zip
│       ├── manifest.json  # Manifest template ({{BOT_ID}}, {{BOT_DOMAIN}} placeholders)
│       ├── color.png      # 192x192 app icon
│       └── outline.png    # 32x32 outline icon
├── frontend/              # React frontend for viewing procedures
│   ├── src/
│   │   ├── App.jsx         # Main app with auth gating + product view
│   │   ├── main.jsx        # Entry point with MsalProvider wrapper
│   │   ├── authConfig.js   # MSAL configuration (Entra client ID, scopes)
│   │   ├── LoginPage.jsx   # Entra ID login page
│   │   ├── AdminPanel.jsx  # Admin UI for managing product-to-group assignments
│   │   └── styles.css
│   ├── index.html
│   ├── Dockerfile          # Multi-stage: Node build → Nginx serve
│   ├── nginx.conf
│   ├── package.json
│   └── vite.config.js
├── pipeline/              # Video processing pipeline (ACA Job)
│   ├── video_indexer_pipeline.py # End-to-end pipeline: submit → poll → segment → write
│   ├── pipeline_entrypoint.py    # ACA Job entrypoint (PIPELINE_MODE: full/submit/segment-only)
│   ├── check_indexing_status.py  # Dev tool: check indexing job status (--live for VI API state)
│   ├── config.py                 # Pipeline-specific environment configuration
│   ├── requirements.txt          # Pipeline Python dependencies
│   └── Dockerfile                # Pipeline container image (python:3.12-slim + ffmpeg)
├── infra/                 # Terraform infrastructure-as-code
│   ├── open/              # Public networking variant (suffix 61)
│   │   ├── main.tf, variables.tf, outputs.tf
│   │   ├── app_service.tf      # App Service Plan + backend/frontend/copilot Web Apps
│   │   ├── auth.tf             # Entra App Registration + app roles
│   │   ├── storage.tf          # Storage Accounts (main + VI + diag)
│   │   ├── acr.tf              # Azure Container Registry
│   │   ├── ai_services.tf      # AI Services + OpenAI + GPT-4o deployment
│   │   ├── ai_foundry.tf       # CogSvc Project (child of AI Services)
│   │   ├── bot_service.tf      # Bot Service + Teams channel
│   │   ├── cosmos_db.tf        # Cosmos DB (access control)
│   │   ├── key_vault.tf        # Key Vault
│   │   ├── pipeline.tf         # Container Apps Jobs + Event Grid
│   │   ├── diagnostics.tf      # Diagnostic settings
│   │   ├── video_indexer.tf    # Azure Video Indexer
│   │   └── env/                # Environment-specific tfvars + backend configs
│   │       ├── dev.tfvars       # Dev variable values
│   │       ├── dev.backend.hcl  # Dev remote state config
│   │       ├── prod.tfvars      # Prod variable values
│   │       └── prod.backend.hcl # Prod remote state config
│   ├── closed/            # Private networking variant (suffix 88)
│   │   ├── (same .tf files as open, plus:)
│   │   ├── networking.tf       # VNet, subnets, NSGs, NAT Gateway
│   │   ├── private_endpoints.tf # Private Endpoints for storage/ACR/Cosmos/AI/KV
│   │   ├── front_door.tf       # Azure Front Door + Private Link to frontend
│   │   ├── README.md           # Closed-infra deployment guide
│   │   └── env/                # Environment-specific tfvars + backend configs
│   │       ├── dev.tfvars       # Dev variable values (B1 SKU, LRS)
│   │       ├── dev.backend.hcl  # Dev remote state config
│   │       ├── prod.tfvars      # Prod variable values (P1v3 SKU, GRS)
│   │       └── prod.backend.hcl # Prod remote state config
│   └── scripts/           # Infrastructure helper scripts
│       ├── setup-tf-backend.sh          # Bootstrap TF remote state (--variant open|closed)
│       ├── assign_entra_permissions.sh  # Grant Entra API permissions post-apply
│       ├── check_ai_foundry_policies.sh # Verify AI Foundry network policies
│       ├── check_ai_policies.sh         # Verify AI Services network policies
│       └── remove_front_door.sh         # Tear down Front Door resources
├── platform-infra/        # Platform infrastructure (dev VM + self-hosted runner)
│   ├── main.tf            # Providers, resource group, data sources
│   ├── variables.tf       # Shared + dev VM + runner input variables
│   ├── outputs.tf         # Dev VM, ACR, and conditional runner outputs
│   ├── dev_vm.tf          # Windows 11 Dev VM + Bastion + NAT Gateway + Key Vault
│   ├── runner.tf          # ACR (always) + optional self-hosted GH Actions runner (ACI)
│   ├── terraform.tfvars.example
│   ├── env/               # Environment-specific variable files
│   │   ├── dev.tfvars      # Dev environment values
│   │   ├── dev.backend.hcl # Dev remote state config
│   │   ├── prod.tfvars     # Prod environment values
│   │   └── prod.backend.hcl # Prod remote state config
│   ├── runner/            # Self-hosted runner Docker files
│   │   ├── Dockerfile     # Runner image (Ubuntu + Azure CLI + Node + Python + ffmpeg)
│   │   ├── setup.sh       # Runner registration script
│   │   └── start.sh       # Entrypoint with cleanup trap
│   └── scripts/
│       └── peer_vnets.sh  # Bidirectional VNet peering + private DNS zone linking
├── samples/               # Sample video helpers
│   ├── download_video.py  # Download test videos with yt-dlp (prefers H.264)
│   └── videos/            # Sample video files (git-ignored, organized by product)
├── .env.example           # Template for local dev env vars
└── .gitignore
```

### Infrastructure folder separation

The project has two independent Terraform roots with separate state:

| Folder | Purpose | Lifecycle |
|--------|---------|-----------|
| `infra/` | **Application infrastructure** — all Azure resources the app needs to run (App Services, storage, AI services, Cosmos DB, pipeline jobs, bot, networking). Has `open/` and `closed/` variants. Deployed per-environment (dev/prod). |  Changes with every feature that adds or modifies Azure resources. |
| `platform-infra/` | **Developer platform** — the Windows dev VM, Azure Bastion, ACR, and optional self-hosted GitHub Actions runner. Shared across environments. | Rarely changes. Deployed once per team/org, then peered to the app VNet. |

They are separate because they have different lifecycles, different audiences (app team vs. platform/DevOps), and you should be able to destroy and recreate the app infrastructure without affecting the dev VM or CI runner.

---

## Initial Configuration

This repository ships with **placeholder values** instead of hardcoded environment-specific names. Before deploying, you need to fill in your own values in the files listed below. All placeholders follow these patterns:

| Placeholder | Meaning | Where to find it |
|-------------|---------|-----------------|
| `<suffix>` | The random numeric suffix Terraform appends to all resource names (e.g. `61`) | `terraform output resource_group_name` → `rg-procgen-dev-61` → suffix is `61` |
| `<your-subscription-id>` | Your Azure subscription ID | `az account show --query id -o tsv` |
| `<your-resource-group>` | Your deployment resource group (e.g. `rg-procgen-dev-61`) | `terraform output resource_group_name` |
| `<your-github-owner>` | Your GitHub org or username | The owner part of your repo URL |

### Files to update

After running `terraform apply` for the first time and noting the suffix from the outputs, update these files:

<details>
<summary><strong>Terraform variable files</strong> — set once before <code>terraform apply</code></summary>

| File | What to set |
|------|------------|
| `infra/closed/terraform.tfvars` | `subscription_id` — set to your Azure subscription ID |
| `infra/closed/env/dev.tfvars` | `subscription_id` (same) |
| `infra/open/env/dev.tfvars` | `subscription_id` (same) |
| `platform-infra/env/dev.tfvars` | `subscription_id`, `github_owner`, `github_repo` |

</details>

<details>
<summary><strong>CI/CD workflow files</strong> — set after first <code>terraform apply</code> (need the suffix)</summary>

All five workflow files in `.github/workflows/` have an `env:` block with placeholder resource names. Replace `<suffix>` with your deployment's numeric suffix:

| File | Variables to update |
|------|-------------------|
| `deploy-backend.yml` | `RESOURCE_GROUP`, `ACR_NAME`, `BACKEND_APP_NAME` |
| `deploy-bot.yml` | `RESOURCE_GROUP`, `ACR_NAME`, `BOT_APP_NAME` |
| `deploy-frontend.yml` | `RESOURCE_GROUP`, `ACR_NAME`, `FRONTEND_APP_NAME`, `BACKEND_APP_URL` |
| `deploy-pipeline.yml` | `RESOURCE_GROUP`, `ACR_NAME`, `SUBMIT_JOB_NAME`, `SEGMENT_JOB_NAME` |
| `build-teams-package.yml` | `RESOURCE_GROUP`, `STORAGE_ACCOUNT` |

Each variable has a `# TODO:` comment indicating it needs to be set.

</details>

<details>
<summary><strong>Terraform backend configs</strong> — auto-generated by <code>setup-tf-backend.sh</code></summary>

These are populated automatically when you run the backend bootstrap script. If you set them up manually, fill in:

| File | What to set |
|------|------------|
| `infra/open/env/dev.backend.hcl` | `resource_group_name`, `storage_account_name` |
| `infra/closed/env/dev.backend.hcl` | Same |
| `platform-infra/env/dev.backend.hcl` | Same |

</details>

<details>
<summary><strong>Platform-infra variables</strong> — set before deploying the developer platform</summary>

| File | What to set |
|------|------------|
| `platform-infra/env/dev.tfvars` | `github_owner`, `github_repo`, `subscription_id` |
| `platform-infra/variables.tf` | Default values for `github_owner` and `github_repo` (or leave empty and use tfvars) |

</details>

> **Tip:** To find all remaining placeholders, run:
> ```bash
> grep -rn '<suffix>\|<your-' --include='*.yml' --include='*.tf' --include='*.tfvars' --include='*.hcl' --include='*.md' --include='*.sh' .
> ```

---

## CI/CD Workflows

All workflows are manually triggered (`workflow_dispatch`) and run on a **self-hosted runner** (see [platform-infra/](platform-infra/) for runner setup). They require an `AZURE_CREDENTIALS` secret configured in the repository.

### Deployment Workflows

| Workflow | File | What it does |
|----------|------|-------------|
| **Deploy Backend** | `deploy-backend.yml` | Builds `procgen-backend` image in ACR, updates the backend App Service container, restarts, and health-checks `/api/products` |
| **Deploy Copilot** | `deploy-bot.yml` | Builds `procgen-copilot` image in ACR, updates the copilot App Service container, restarts, and health-checks `/api/health` |
| **Deploy Frontend** | `deploy-frontend.yml` | Builds `procgen-frontend` image in ACR (with `VITE_API_BASE_URL` build arg), updates the frontend App Service container, restarts, and health-checks the root URL |
| **Deploy Pipeline** | `deploy-pipeline.yml` | Builds `procgen-pipeline` image in ACR, then updates both Container Apps Jobs (`submit` and `segment`) to the new image tag |
| **Build Teams Package** | `build-teams-package.yml` | Builds the Teams app zip (prompts for `bot_domain` and `bot_id`), uploads as a GitHub artifact. Optionally uploads to blob storage. |

### How to trigger

1. Go to the repository on GitHub
2. Click **Actions** in the top navigation
3. Select the workflow from the left sidebar
4. Click **Run workflow**, fill in any required inputs, and click the green button

### Secrets and environment variables

| Secret / Variable | Where to set | Used by |
|-------------------|-------------|---------|
| `AZURE_CREDENTIALS` | Repository → Settings → Secrets → Actions | All workflows — Azure CLI login (`azure/login@v2`) |

The `AZURE_CREDENTIALS` secret is a JSON service principal with Contributor access to the resource group. Create it with:

```bash
az ad sp create-for-rbac \
  --name "github-actions-procgen" \
  --role Contributor \
  --scopes /subscriptions/<SUBSCRIPTION_ID>/resourceGroups/<RESOURCE_GROUP> \
  --sdk-auth
```

Copy the JSON output into the `AZURE_CREDENTIALS` repository secret.

### Configuring workflow resource names

Each workflow has placeholder resource names in its `env:` block (marked with `# TODO:` comments). Before running any workflow, replace `<suffix>` with your deployment's numeric suffix.

For example, if `terraform output resource_group_name` returns `rg-procgen-dev-42`, your suffix is `42`. Update the workflow files:

```yaml
# .github/workflows/deploy-backend.yml
env:
  RESOURCE_GROUP: rg-procgen-dev-42
  ACR_NAME: acrprocgendev42
  BACKEND_APP_NAME: app-backend-procgen-dev-42
```

See the [Initial Configuration](#initial-configuration) section for the full list of files and variables.

---

## Local API + Frontend Development (Phase 4)

### Backend API endpoints

| Endpoint | Description |
|----------|-------------|
| `GET /api/health` | Health check |
| `GET /api/me` | Current user info (name, OID, roles) — requires auth |
| `GET /api/products` | List products filtered by user's Entra group memberships |
| `GET /api/products/{id}/steps` | Get ordered steps with clip URLs (403 if no access) |
| `GET /clips/{path}` | Proxy clip video from `processed-clips` blob container (RBAC auth) |
| `GET /api/admin/product-groups` | All product-to-group assignments (Admin only) |
| `PUT /api/admin/product-groups/{id}` | Set Entra groups for a product (Admin only) |
| `DELETE /api/admin/product-groups/{id}` | Remove a product's group assignments (Admin only) |
| `GET /api/admin/available-groups` | List Entra security groups for dropdown (Admin only) |
| `POST /api/pipeline/vi-callback` | Video Indexer completion callback — triggers segment-only ACA Job (no auth) |

The API reads procedure JSON from `metadata/procedures/` in blob storage.
If storage is unavailable (e.g. no credentials), it falls back to built-in mock data.

Clip URLs returned by the steps endpoint use the `/clips/` proxy path so the
browser does not need Azure AD credentials to play videos.

Expected metadata blob shape (`metadata/procedures/<product-id>.json`):

```json
{
  "id": "brake-caliper",
  "name": "Brake Caliper Rebuild",
  "description": "Step-by-step rebuild procedure",
  "sourceVideoFilename": "How_to_rebuild_a_brake_caliper.mp4",
  "updatedAt": "2026-02-16T10:00:00Z",
  "steps": [
    {
      "stepNumber": 1,
      "title": "Disassemble the caliper",
      "description": "Remove pads and pins in sequence.",
      "clipPath": "brake-caliper/step-01.mp4",
      "durationSeconds": 42
    }
  ]
}
```

Procedure documents are generated by the indexing pipeline after Video Indexer
processing completes. The pipeline performs:

1. **Submission** — scans `raw-videos` container, submits new videos to Azure Video Indexer (direct-upload mode, SAS-free)
2. **Polling** — checks `indexing-jobs/*.json` manifests, updates status from Video Indexer API (`/Videos/{id}/Index`)
3. **Segmentation** — for completed jobs, downloads raw video, extracts step time ranges from VI insights (shots + transcript), uses `ffmpeg` to splice clips, uploads clips to `processed-clips/`, writes procedure JSON to `metadata/procedures/<product-id>.json`

### Run the Video Indexer pipeline

#### Cloud (ACA Job — production)

The pipeline runs as two **Azure Container Apps Jobs** in a shared Container Apps Environment, triggered automatically when a new blob is uploaded to `raw-videos/`. The flow is:

1. **Event Grid** detects new blob → KEDA scaler triggers **submit job** (`job-submit-<base_name>`, 0.25 CPU / 0.5Gi)
2. Submit job submits videos to Video Indexer with a callback URL, then exits
3. **Video Indexer** completes processing → sends callback to backend `/api/pipeline/vi-callback`
4. Backend starts the **segment job** (`job-segment-<base_name>`, 2 CPU / 4Gi) — downloads insights, splices clips with ffmpeg, writes procedure JSON

To manually trigger submission:

```bash
az containerapp job start \
  --name job-submit-<base_name> \
  --resource-group rg-procgen-dev-<suffix>
```

#### Local (for development/debugging)

```bash
cd pipeline
source /path/to/.venv-wsl/bin/activate
source <(bash ../backend/scripts/export_foundry_env.sh --resource-group <your-rg>)
python video_indexer_pipeline.py --resource-group <your-rg> --verbose
```

Prerequisites:
- `az login` in WSL
- `ffmpeg` installed in WSL (`sudo apt-get install -y ffmpeg`)
- Environment variables set (use `backend/scripts/export_foundry_env.sh`)

### Run backend (aiohttp)

```bash
cd backend
export PORT=8000
export AZURE_STORAGE_ACCOUNT_NAME=<your-storage-account>
export AZURE_STORAGE_BLOB_ENDPOINT=https://<your-storage-account>.blob.core.windows.net/
python app.py
```

The backend serves the REST API on port 8000. The `/clips/` route proxies video
files from blob storage using `DefaultAzureCredential` (requires `az login`).

### Run bot (aiohttp)

```bash
cd copilot
export SKIP_AGENT_INIT=1  # skip AI Foundry agent init for local dev
export PORT=3978
python app.py
```

The bot serves the `/api/messages` endpoint on port 3978. Set `SKIP_AGENT_INIT=1`
when you don't need AI Foundry agent functionality (e.g. local testing without
Azure resources).

### Run frontend (React + Vite)

```bash
cd frontend
npm install
npm run dev
```

Open http://localhost:5173. The Vite dev server proxies `/api/*` and `/clips/*`
requests to `http://localhost:8000`. Set `VITE_API_TARGET` to change the backend URL.

---

## 1. Deploy Infrastructure

### 1.1 Configure environment variables

```bash
cp .env.example .env
```

Edit `.env` and set your Azure subscription ID (no quotes):

```
TF_VAR_subscription_id=your-subscription-id-here
```

Load the environment variables:

```bash
# Linux / macOS / WSL
set -a && source .env && set +a

# PowerShell
Get-Content .env | ForEach-Object { if ($_ -match '^\s*([^#]\S+?)\s*=\s*(.+)') { [System.Environment]::SetEnvironmentVariable($Matches[1], $Matches[2]) } }
```

### 1.2 Create the Terraform state storage account

Terraform state is stored remotely in Azure Blob Storage (Entra ID auth, no shared keys). Run the bootstrap script once per environment to create the storage account inside your existing resource group:

```bash
# One-time setup — prompts for subscription + resource group, creates storage account
bash infra/scripts/setup-tf-backend.sh
```

The script will:
1. Prompt you to log in (if not already) and select a subscription
2. List resource groups and ask which one to use (e.g. `rg-procgen-dev-<suffix>`)
3. Extract the numeric suffix and create `sttfstateprocgen<suffix>` in that RG
4. Create the `tfstate` container and grant you Storage Blob Data Contributor
5. Generate `infra/open/env/{env}.backend.hcl` with the correct values

You can also pass flags to skip prompts: `--resource-group rg-procgen-dev-<suffix> --environment dev`

> Note: The RBAC role assignment may take 1-2 minutes to propagate before `terraform init` will succeed.

### 1.3 Initialize and deploy Terraform

```bash
cd infra/open

# First time — initialize with the remote backend config for your environment:
terraform init -backend-config="env/dev.backend.hcl"

# Plan and apply:
terraform plan  -var-file="env/dev.tfvars"
terraform apply -var-file="env/dev.tfvars"
```

To switch environments, re-initialize with a different backend config:

```bash
terraform init -reconfigure -backend-config="env/prod.backend.hcl"
terraform plan  -var-file="env/prod.tfvars"
terraform apply -var-file="env/prod.tfvars"
```

If you are migrating from local state to the remote backend, run `terraform init -migrate-state -backend-config="env/dev.backend.hcl"` instead of `terraform init` and confirm the migration when prompted.

> Note: If you get RBAC propagation errors (409 Conflict) on the first apply, wait a minute and run `terraform apply` again. Azure role assignments can take a few seconds to propagate.

### 1.4 Note the outputs

After a successful apply, note the key output values:

```bash
terraform output
```

Key outputs you'll need:
- `app_service_url` — the web application URL
- `app_service_name` — needed for deployment
- `bot_app_id` — the bot's managed identity client ID
- `resource_group_name` — the resource group name

---

## 2. Deploy Services to Azure

The backend, bot, and frontend each run as separate Docker containers on Azure App Service. Deployments use `az acr build` to build images remotely in ACR — no local Docker installation required.

### 2.1 Build and push the backend image

```bash
az acr build --registry acrprocgendev<suffix> --image procgen-backend:latest --file Dockerfile backend/
```

### 2.2 Build and push the bot image

```bash
az acr build --registry acrprocgendev<suffix> --image procgen-copilot:latest --file Dockerfile copilot/
```

### 2.3 Restart the App Services to pull new images

```bash
az webapp restart --resource-group rg-procgen-dev-<suffix> --name app-backend-procgen-dev-<suffix>
az webapp restart --resource-group rg-procgen-dev-<suffix> --name app-copilot-procgen-dev-<suffix>
```

### 2.4 Verify the deployments

Check the health endpoint:

```bash
curl https://app-backend-procgen-dev.azurewebsites.net/api/health
```

Expected response:
```json
{"status": "healthy", "service": "procedure-generation"}
```

### 2.4 Test the bot endpoint in Azure

In the Azure Portal:
1. Navigate to **Bot Services** → `bot-procgen-dev`
2. Click **Test in Web Chat**
3. The bot should greet you and prompt for a video upload

---

## 3. Deploy the Pipeline

The video processing pipeline runs as two Container Apps Jobs (submit + segment) triggered by Event Grid and VI callback respectively. Both use the same Docker image.

### 3.1 Build and push the pipeline image

```bash
az acr build \
  --registry acrprocgendev<suffix> \
  --image procgen-pipeline:latest \
  pipeline/
```

### 3.2 Update the ACA Job images (optional)

Both jobs are configured to pull `:latest`, but you can pin to a specific tag:

```bash
# Update submit job
az containerapp job update \
  --name job-submit-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --image acrprocgendev<suffix>.azurecr.io/procgen-pipeline:latest

# Update segment job
az containerapp job update \
  --name job-segment-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --image acrprocgendev<suffix>.azurecr.io/procgen-pipeline:latest
```

### 3.3 Set backend env vars for VI callback

The backend needs these settings to start segment job executions when Video Indexer calls back. Since the backend App Service uses `ignore_changes = [app_settings]`, set them manually:

```bash
az webapp config appsettings set \
  --name app-backend-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --settings \
    SEGMENT_JOB_NAME=job-segment-procgen-dev-<suffix> \
    PIPELINE_RESOURCE_GROUP=rg-procgen-dev-<suffix> \
    AZURE_SUBSCRIPTION_ID=<your-subscription-id>
```

### 3.4 Verify the pipeline

Upload a video to the `raw-videos` container. The Event Grid trigger should start the submit job automatically. Monitor executions:

```bash
# Check submit job runs
az containerapp job execution list \
  --name job-submit-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --output table

# Check segment job runs (triggered after VI callback)
az containerapp job execution list \
  --name job-segment-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --output table
```

---

## 4. Deploy the Agent to Microsoft Teams

### 4.1 Teams app manifest

The Teams app manifest and icon files are in `copilot/teams_package/`:
- `manifest.json` — manifest template with `{{BOT_ID}}` and `{{BOT_DOMAIN}}` placeholders
- `color.png` — 192x192 px app icon
- `outline.png` — 32x32 px outline icon

The app displays as **Manual Procedure Generator** in Teams. To change the name, edit `name.short` and `name.full` in `manifest.json` before building the package.

### 4.2 Package the Teams app

The build script substitutes your bot's domain and ID into the manifest and produces a zip ready for Teams upload.

```bash
# Get values from Terraform
BOT_DOMAIN=$(terraform -chdir=infra/closed output -raw copilot_default_hostname)
BOT_ID=$(terraform -chdir=infra/closed output -raw bot_app_id)

# Build the package
python copilot/teams_package/build-teams-package.py \
  --bot-domain "$BOT_DOMAIN" \
  --bot-id "$BOT_ID"
```

Output: `artifacts/teams-packages/manual-procedure-generator.zip`

You can also build the package via the **Build Teams Package** GitHub Actions workflow (Actions → Build Teams Package → Run workflow). It prompts for `bot_domain` and `bot_id`, then uploads the zip as a downloadable GitHub artifact.

### 4.3 Upload to Teams

#### Option A: Sideload for testing (recommended for POC)

1. Open **Microsoft Teams**
2. Click **Apps** in the left sidebar
3. Click **Manage your apps** → **Upload an app**
4. Select **Upload a custom app** (or **Upload an app to your org's app catalog** if you have admin access)
5. Select `manual-procedure-generator.zip` from `artifacts/teams-packages/`
6. Click **Add** to install the bot

#### Option B: Admin deployment (org-wide)

1. Go to the [Teams Admin Center](https://admin.teams.microsoft.com)
2. Navigate to **Teams apps** → **Manage apps**
3. Click **Upload new app**
4. Upload `manual-procedure-generator.zip` from `artifacts/teams-packages/`
5. The app will be available to users in your organization

### 4.4 Test the agent in Teams

1. Open **Microsoft Teams**
2. Find **Manual Procedure Generator** in your apps or chat
3. Start a conversation — the bot should greet you
4. Upload a video file by dragging it into the chat or using the attachment button
5. When prompted, type the product name
6. The bot will upload the video to Azure Blob Storage and confirm

---

## Authentication Notes

- **All service-to-service auth** uses Managed Identity (MSI) + Azure RBAC — no keys or SAS tokens
- **Bot auth** uses a User Assigned Managed Identity (no app registration secrets)
- **Storage access** is disabled for shared keys (main and diag); VI storage has shared keys enabled (Video Indexer requirement). All access is via Entra ID where possible
- **AI Services / OpenAI** have local auth disabled; access is via RBAC role assignments
- **Web UI auth** uses Entra ID via MSAL.js (SPA redirect flow) with JWT validation on the backend
- **App Roles**: `Admin` (full access, manage product group assignments) and `Reader` (view products assigned to their Entra groups)
- **Entra group-based access control**: Products are assigned to Entra ID security groups via the Admin Panel. Users who belong to a product's groups can view that product. Group IDs come from the JWT `groups` claim (with Graph API fallback for >200 groups). Admins see everything and manage assignments via the Admin Panel.
- **Access control data** stored in Cosmos DB (NoSQL API, serverless) — `product-groups` container in the `access-control` database. User group memberships are managed in Entra ID, not in the app.

---

## 5. Deploy the Frontend

The frontend is a React SPA served by Nginx in a separate App Service container.

### 4.1 Build and push the frontend image

Auth credentials are baked into the JS bundle at build time via Vite env vars. Get the values from Terraform outputs:

```bash
cd infra/open
terraform output entra_client_id
terraform output entra_tenant_id
terraform output entra_api_scope
```

Build the image:

```bash
az acr build \
  --registry acrprocgendev<suffix> \
  --image procgen-frontend:latest \
  --build-arg VITE_API_BASE_URL=https://app-backend-procgen-dev-<suffix>.azurewebsites.net \
  --build-arg VITE_ENTRA_CLIENT_ID=<entra_client_id output> \
  --build-arg VITE_ENTRA_TENANT_ID=<entra_tenant_id output> \
  --build-arg VITE_ENTRA_API_SCOPE=<entra_api_scope output> \
  frontend/
```

### 4.2 Restart the frontend App Service

```bash
az webapp restart --resource-group rg-procgen-dev-<suffix> --name app-frontend-procgen-dev-<suffix>
```

### 4.3 Set backend Entra env vars

The backend App Service uses `ignore_changes = [app_settings]` in Terraform (to avoid reverting settings set by scripts). If `ENTRA_CLIENT_ID` and `ENTRA_TENANT_ID` are not yet in the backend app settings, set them manually:

```bash
az webapp config appsettings set \
  --name app-backend-procgen-dev-<suffix> \
  --resource-group rg-procgen-dev-<suffix> \
  --settings \
    ENTRA_CLIENT_ID=<entra_client_id output> \
    ENTRA_TENANT_ID=<entra_tenant_id output>
```

### 4.4 Configure access control

1. Sign in to the web app as an Admin user
2. Click the **Admin** tab in the top nav bar
3. For each product, assign one or more Entra ID security groups using the group picker
4. Reader users will only see products whose assigned groups overlap with their own Entra group memberships
5. User group memberships are managed in Entra ID (Azure Portal → Groups), not in this app

---

## Troubleshooting

| Issue | Solution |
|-------|----------|
| `terraform apply` 409 RoleAssignmentExists | Role was already created (possibly by Azure automatically). Import it or remove the resource from state: `terraform state rm <resource>` |
| Bot returns 401 in Web Chat | Verify `MICROSOFT_APP_ID` and `MICROSOFT_APP_TENANT_ID` are set correctly in App Service settings |
| Storage 403 Forbidden | Ensure App Service MSI has `Storage Blob Data Contributor` role on the storage account. RBAC can take a few minutes to propagate |
| Health endpoint not responding | Check App Service logs: `az webapp log tail --resource-group rg-procgen-dev --name app-backend-procgen-dev` |
| Video player not loading clips | Ensure `clipUrl` uses `/clips/` proxy path (not direct blob URL). Restart backend with storage env vars set |
| Pipeline 404 on Video Indexer | The VI API requires `/Videos/{id}/Index` endpoint (bare `/Videos/{id}` returns 404 on some accounts). Already fixed in `video_indexer_pipeline.py` |
| `ffmpeg not found` during segmentation | Install ffmpeg in WSL: `sudo apt-get install -y ffmpeg` |
| `SKIP_AGENT_INIT` not working | Ensure it's set as a shell env var in WSL, not just PowerShell. Use `export SKIP_AGENT_INIT=1` |
| Login page not showing | Ensure frontend was built with `--build-arg VITE_ENTRA_CLIENT_ID=...`. Without it, auth is disabled and the app renders without login |
| Login redirect fails / "page might be having issues" | The SPA scope must match the Application ID URI. Use `api://procgen-web-{base_name}/access_as_user` (not `{client_id}/.default`) |
| Users see all products despite group assignments | Ensure `ENTRA_CLIENT_ID` and `ENTRA_TENANT_ID` are set on the **backend** App Service. Without them, the auth middleware injects a mock Admin user. Also ensure the Entra App Registration has `groupMembershipClaims: SecurityGroup` set |
| Admin panel saves don't persist | Verify the backend App Service MSI has the Cosmos DB `Cosmos DB Built-in Data Contributor` role on the Cosmos DB account. Check that the `access-control` database and `product-groups` container exist |
| Terraform won't update backend app settings | The backend uses `lifecycle { ignore_changes = [app_settings] }`. Set Entra env vars manually via `az webapp config appsettings set` |
| Backend `OSError: address already in use` | Kill the old process: `fuser -k 8000/tcp` then restart |
| Teams app won't sideload | Ensure your Teams admin has enabled custom app uploads in the Teams Admin Center |
| `The project does not exist` while creating agent | Re-export env vars from the deployed resource group: `eval "$(bash copilot/scripts/export_foundry_env.sh --resource-group <your-resource-group>)"` and retry deploy |
| `UserError: No backend service has been configured to receive requests for this URI` | Use the Foundry Agents endpoint (`properties.agentsEndpointUri`) or pass the semicolon connection string format (`<region>.api.azureml.ms;<subscription-id>;<resource-group>;<project-name>`) |
| `Bearer token authentication is not permitted for non-TLS protected URLs` | Ensure the deploy script uses an HTTPS endpoint (or use the semicolon connection string and let the script convert it) |
| Cognitive Services 409 soft-delete conflict | Purge soft-deleted resources before apply: `bash infra/purge_soft_deleted.sh --resource-group <your-resource-group> --subscription-id <your-subscription-id>` |
