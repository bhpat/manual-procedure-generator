# Dev Container Setup Guide

This project includes a [Dev Container](https://containers.dev/) configuration that provides a ready-to-go development environment with all required tools pre-installed.

## Prerequisites

Before opening the dev container, ensure you have:

1. **Docker Desktop** (Windows/Mac) or **Docker Engine** (Linux)
   - [Install Docker Desktop](https://www.docker.com/products/docker-desktop/)
   - Docker must be running before you open the container

2. **VS Code** with the **Dev Containers** extension
   - Extension ID: `ms-vscode-remote.remote-containers`
   - Install from the Extensions sidebar or run:
     ```
     code --install-extension ms-vscode-remote.remote-containers
     ```

3. **Azure subscription** with resources already deployed (or access to deploy them)

4. **(Optional) GitHub Copilot subscription** — the container includes Copilot extensions

## Opening the Dev Container

### Option A: From VS Code (recommended)

1. Open the project folder in VS Code
2. VS Code will detect the `.devcontainer/` folder and show a notification:
   > **"Folder contains a Dev Container configuration file. Reopen folder to develop in a container?"**
3. Click **"Reopen in Container"**
4. Wait for the container to build (first time takes ~3-5 minutes; subsequent opens are cached)

If you miss the notification:
1. Press `Ctrl+Shift+P` (or `Cmd+Shift+P` on Mac) to open the Command Palette
2. Type **"Dev Containers: Reopen in Container"** and select it

### Option B: From the Command Palette

1. Press `Ctrl+Shift+P`
2. Select **"Dev Containers: Open Folder in Container..."**
3. Browse to the project folder

### Option C: From GitHub Codespaces

1. Go to the GitHub repository
2. Click **Code** → **Codespaces** → **Create codespace on main**
3. The codespace will use this dev container configuration automatically

## What's Included

### Tools (pre-installed)

| Tool | Version | Purpose |
|------|---------|---------|
| Python | 3.12 | Backend API, Teams bot, pipeline |
| Node.js | 20 LTS | Frontend React/Vite app |
| Terraform | 1.14+ | Infrastructure as Code |
| Azure CLI | Latest | Azure resource management |
| GitHub CLI | Latest | Issue/PR management |
| ffmpeg | System | Video clip segmentation |
| Docker | In-container | Building container images |
| jq | System | JSON processing in scripts |

### Python Packages (pre-installed)

All dependencies from `backend/requirements.txt`, `copilot/requirements.txt`, and `pipeline/requirements.txt` are pre-installed globally, including:
- `aiohttp` — async web server
- `azure-storage-blob`, `azure-identity`, `azure-cosmos` — Azure SDK
- `botbuilder-core` — Bot Framework
- `openai` — LLM integration
- `PyJWT` — Entra ID JWT validation
- `python-dotenv` — `.env` file loading

### VS Code Extensions (auto-installed)

| Extension | Purpose |
|-----------|---------|
| **Python** (`ms-python.python`) | Python language support, IntelliSense |
| **Debugpy** (`ms-python.debugpy`) | Python debugging |
| **Ruff** (`charliermarsh.ruff`) | Fast Python linter/formatter |
| **ESLint** (`dbaeumer.vscode-eslint`) | JavaScript linting |
| **Prettier** (`esbenp.prettier-vscode`) | JS/JSON/CSS formatting |
| **Terraform** (`hashicorp.terraform`) | HCL syntax, auto-format, validation |
| **Azure Resources** (`ms-azuretools.vscode-azureresourcegroups`) | Browse Azure resources |
| **Azure App Service** (`ms-azuretools.vscode-azureappservice`) | App Service management |
| **Docker** (`ms-azuretools.vscode-docker`) | Dockerfile support, container management |
| **GitLens** (`eamodio.gitlens`) | Git blame, history, annotations |
| **GitHub Copilot** (`github.copilot`) | AI code completion |
| **GitHub Copilot Chat** (`github.copilot-chat`) | AI chat assistant |
| **REST Client** (`humao.rest-client`) | Test API endpoints from `.http` files |
| **Markdown All in One** (`yzhang.markdown-all-in-one`) | Markdown editing |
| **Markdown Mermaid** (`bierner.markdown-mermaid`) | Mermaid diagram preview |
| **YAML** (`redhat.vscode-yaml`) | YAML validation |

### Port Forwarding

The container automatically forwards these ports:

| Port | Service | Auto-Action |
|------|---------|-------------|
| 5173 | Frontend (Vite) | Opens in browser |
| 8000 | Backend API | Notification |
| 3978 | Teams Bot | Notification |

## First-Time Setup

After the container opens, follow these steps:

### 1. Authenticate with Azure

```bash
az login
```

This opens a browser for interactive login. If you're in a Codespace or headless environment:

```bash
az login --use-device-code
```

### 2. Set your target subscription

```bash
az account set --subscription "<your-subscription-id>"
```

### 3. Populate environment variables

The post-create script generates `.env` templates in `backend/` and `copilot/`. Fill them in using one of these methods:

**Option A: Auto-discover from your Azure resource group** (recommended)
```bash
source <(bash backend/scripts/export_foundry_env.sh --resource-group <your-resource-group>)
```

**Option B: Manually edit the `.env` files**
```bash
# Edit backend/.env
code backend/.env

# Edit copilot/.env (if working on the bot)
code copilot/.env
```

Key variables to set:
| Variable | Where to find it |
|----------|-----------------|
| `AZURE_STORAGE_ACCOUNT_NAME` | `terraform output -raw storage_account_name` |
| `AZURE_STORAGE_BLOB_ENDPOINT` | `terraform output -raw storage_blob_endpoint` |
| `ENTRA_CLIENT_ID` | `terraform output -raw entra_client_id` |
| `ENTRA_TENANT_ID` | `az account show --query tenantId -o tsv` |

### 4. Initialize Terraform (if working on infra)

```bash
cd infra/closed
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform plan
```

## Running the Services

Open separate terminals in VS Code (`Ctrl+Shift+\``) for each service:

### Backend API

```bash
cd backend
export PORT=8000
python app.py
# Listening on http://localhost:8000
```

### Frontend

```bash
cd frontend
npm run dev
# Open http://localhost:5173
```

The Vite dev server proxies `/api/*` and `/clips/*` to `http://localhost:8000` automatically.

### Teams Bot (optional)

```bash
cd copilot
export SKIP_AGENT_INIT=1 PORT=3978
python app.py
# Listening on http://localhost:3978
```

### Pipeline (manual run)

```bash
cd pipeline
python video_indexer_pipeline.py --resource-group <your-rg> --verbose
```

## Useful VS Code Features

### Command Palette Shortcuts

| Action | Command |
|--------|---------|
| Open a terminal | `Ctrl+Shift+\`` |
| Run Python file | `F5` (with Python file open) |
| Format document | `Shift+Alt+F` |
| Go to file | `Ctrl+P` |
| Search across files | `Ctrl+Shift+F` |
| Toggle sidebar | `Ctrl+B` |

### Debugging

The Python and Debugpy extensions are pre-installed. To debug a service:

1. Open the service's `app.py` file
2. Set breakpoints by clicking the gutter (left of line numbers)
3. Press `F5` or go to **Run → Start Debugging**
4. Select **"Python: Current File"** if prompted

### REST Client

Create `.http` files to test API endpoints directly from VS Code:

```http
### Health check
GET http://localhost:8000/api/health

### List procedures (requires auth token)
GET http://localhost:8000/api/procedures
Authorization: Bearer {{token}}
```

### Azure Resources Sidebar

1. Click the Azure icon in the Activity Bar (left sidebar)
2. Sign in if prompted
3. Browse your subscription's resources, App Services, storage accounts, etc.

## Rebuilding the Container

If you change the Dockerfile or devcontainer.json:

1. Press `Ctrl+Shift+P`
2. Select **"Dev Containers: Rebuild Container"** (keeps volumes)
3. Or **"Dev Containers: Rebuild Without Cache"** (full rebuild)

## Troubleshooting

| Problem | Fix |
|---------|-----|
| Container build fails on Docker | Ensure Docker Desktop is running and has at least 4GB RAM allocated |
| `az login` fails | Try `az login --use-device-code` for headless environments |
| Python packages not found | Run `pip install -r backend/requirements.txt` (they should be pre-installed) |
| Terraform init fails | Ensure you have a `terraform.tfvars` file — see Step 4 above |
| Port already in use | Check if another service is using the port: `lsof -i :<port>` |
| Extensions not loading | Rebuild the container: `Ctrl+Shift+P` → "Dev Containers: Rebuild Container" |
| Git permission errors | Run `git config --global --add safe.directory /workspaces/coherent-video-guide` |
