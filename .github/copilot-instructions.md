# Copilot Instructions — Procedure Generation

## Project Overview
This is a POC app called "Procedure Generation" that generates step-by-step work instructions from product build videos. Engineers upload videos via a Microsoft Teams bot agent, which stores them in Azure Blob Storage. Videos are indexed by Azure Video Indexer, segmented into step clips using ffmpeg, and viewable as procedures on a React web app.

## Architecture
- **Backend API** (`backend/`): Python aiohttp server serving the REST API, clip proxy, admin panel endpoints, and pipeline triggers. Protected by Entra ID JWT middleware. Runs on its own App Service (`app-backend-{base_name}`).
- **Teams Bot** (`copilot/`): Python aiohttp server using Bot Framework SDK (`botbuilder-core`, `botbuilder-integration-aiohttp`). Handles Teams messages, downloads video attachments, validates file format and codec compatibility with Video Indexer, uploads them to Azure Blob Storage, and delegates AI conversation to the AI Foundry Agent. Runs on its own App Service (`app-copilot-{base_name}`).
- **Video validator** (`copilot/video_validator.py`): Pure-Python file format and codec validator. Checks file extension against a supported whitelist. For MP4/MOV containers, parses ISOBMFF atoms to detect the video codec and rejects unsupported codecs (e.g. AV1). No ffmpeg or external binaries required.
- **Storage client factory** (`storage_client.py` in both backend/ and copilot/): Shared `BlobServiceClient` factory — single credential, single lifecycle. Each service has its own copy.
- **Auth middleware** (`backend/auth_middleware.py`): Validates Entra ID v2.0 JWTs using PyJWT + JWKS. Attaches user OID, name, and roles to requests. Skips auth for `/api/health` and `/clips/*`.
- **Access control** (`backend/access_control.py`): `AccessControlRepository` manages product-to-Entra-group mappings in Cosmos DB (NoSQL). Products are assigned to Entra security groups; users who belong to those groups can view the products. Admins bypass all filtering.
- **Video Indexer Pipeline** (`pipeline/`): End-to-end pipeline that submits raw videos to Azure Video Indexer (direct-upload, SAS-free), polls for completion, extracts step ranges from insights, splices clips with ffmpeg, and writes procedure metadata. Runs as Azure Container Apps Jobs.
- **React Frontend** (`frontend/`): Vite-based React app with MSAL.js authentication. Shows a login page for unauthenticated users. Authenticated users see product procedures with embedded video players. Admin users can manage product-to-group assignments via an Admin Panel. Proxies `/api/*` and `/clips/*` to the Python backend.
- **Infrastructure** (`infra/`): All Azure resources defined in Terraform. Has `open/` (public) and `closed/` (private networking) variants. Includes Entra App Registration with app roles (`auth.tf`).
- **Deployment**: Backend, bot, and frontend each run as separate Docker containers on Azure App Service (shared App Service Plan). Images are built remotely using `az acr build` against Azure Container Registry. No local Docker required. Frontend requires Entra build args (`VITE_ENTRA_CLIENT_ID`, `VITE_ENTRA_TENANT_ID`, `VITE_ENTRA_API_SCOPE`).
- **Teams integration**: Bot is registered as an Azure Bot Service resource, connected via the MS Teams channel. Teams app manifest and icons live in `copilot/teams_package/`.

## Key Technical Decisions
- **Backend and bot are fully decoupled services** — they share no runtime state. Each has its own App Service, Dockerfile, requirements.txt, and independent deployment. Shared modules (`config.py`, `storage_client.py`) are copied into each service directory.
- **All service-to-service auth uses Managed Identity (MSI) + Azure RBAC** — no service keys, no SAS tokens, no app registration secrets.
- **Web UI auth** uses Entra ID with MSAL.js (SPA redirect flow) and PyJWT backend validation. App roles: Admin and Reader.
- **Entra group-based access control**: Products are assigned to Entra ID security groups. Users who belong to a product's groups can view that product. Group IDs come from the JWT `groups` claim (with Graph API fallback for >200 groups). Product-to-group mappings stored in Cosmos DB (serverless, NoSQL API). User group memberships are managed in Entra ID, not in the app.
- **Bot auth** uses a User Assigned Managed Identity on the bot App Service. When running locally, `MICROSOFT_APP_ID` is left empty for anonymous mode.
- **Backend auth** uses a System Assigned Managed Identity on the backend App Service for storage, Cosmos, and pipeline job access. No bot MSI needed.
- **Storage account** has shared key access disabled (main and diag); VI storage has shared keys enabled (Video Indexer requirement). All access is via Entra ID where possible.
- **Three storage accounts**: Main (`stprocgendev{suffix}`) for app data (raw-videos, processed-clips, metadata), VI (`stviprocgendev{suffix}`) for Video Indexer encoded/input containers, Diag (`stdiagprocgendev{suffix}`) for platform diagnostic logs. All enforce TLS 1.2 minimum.
- **Shared BlobServiceClient factory** (`storage_client.py`): Single credential + one `BlobServiceClient` per storage account, injected into all modules. See GitHub issue #48.
- **Video Indexer API**: Uses `/Videos/{id}/Index` endpoint (the bare `/Videos/{id}` returns 404 on some VI accounts).
- **Video format validation**: The Teams bot validates uploaded files before processing. Extension check rejects non-video files (e.g. `.docx`, `.pdf`). For MP4/MOV, ISOBMFF atom parsing detects unsupported codecs (e.g. AV1) and rejects them with a user-friendly message including the ffmpeg re-encode command. Supported video codecs: H.264, H.265, MPEG-4, VP8/VP9.
- **Video ingest**: Direct-upload mode — raw video bytes are sent directly to VI via RBAC, no SAS tokens.
- **Clip serving**: Backend proxies clips from blob storage via `/clips/{path}` route so browsers don't need Azure AD credentials.
- **Segmentation**: Uses ffmpeg (libx264/veryfast/crf23) to extract clips based on Video Indexer insights (shots, transcript, scenes).
- **Agent init bypass**: Set `SKIP_AGENT_INIT=1` for bot local dev when AI Foundry endpoint isn't needed—`AgentHelper` defers `AIProjectClient` creation to `initialize()`.
- **AI Foundry** uses the CogSvc Project model — `aiproj-procgen-dev` is an `azapi_resource` child of the AI Services account (`ai-procgen-dev`), not the old Hub/Project workspace model. No Hub resource or workspace connections exist.
- **gpt-4o deployment** is on the AI Services account (`ai-procgen-dev`), not the Azure OpenAI account (`oai-procgen-dev`). Both the pipeline and bot use the AI Services endpoint.
- **Pipeline RBAC** grants `Cognitive Services OpenAI User` on the AI Services account (not Azure OpenAI). Pipeline `AZURE_OPENAI_ENDPOINT` points to `azurerm_cognitive_account.ai_services.endpoint`.
- **App_settings lifecycle**: Terraform uses `ignore_changes = [app_settings]` on both backend and copilot App Services to avoid reverting settings set by scripts. New env vars must be set manually via `az webapp config appsettings set`.
- **Frontend auth build args**: `VITE_ENTRA_CLIENT_ID`, `VITE_ENTRA_TENANT_ID`, and `VITE_ENTRA_API_SCOPE` are baked into the JS bundle at Docker build time. The API scope must use the Application ID URI format (`api://procgen-web-{base_name}/access_as_user`), not `{client_id}/.default` (which Entra rejects for SPAs).

## Local Development
```bash
# Set env vars from Azure resources
source <(bash backend/scripts/export_foundry_env.sh --resource-group <your-rg>)

# Run backend API (separate terminal)
cd backend
export PORT=8000
python app.py

# Run bot (separate terminal, if needed)
cd copilot
export SKIP_AGENT_INIT=1 PORT=3978
python app.py

# Run frontend (separate terminal)
cd frontend
npm run dev
# Open http://localhost:5173

# Run video indexer pipeline
cd pipeline
python video_indexer_pipeline.py --resource-group <your-rg> --verbose
```

Prerequisites: `az login` in WSL, `ffmpeg` installed (`sudo apt-get install -y ffmpeg`), Python 3.12+ venv activated.

## Resource Names (parameterized per environment)
| Resource | Pattern |
|----------|---------|
| Resource Group | `rg-procgen-dev-{suffix}` |
| App Service (backend) | `app-backend-procgen-dev-{suffix}` |
| App Service (copilot) | `app-copilot-procgen-dev-{suffix}` |
| App Service (frontend) | `app-frontend-procgen-dev-{suffix}` |
| Bot Service | `bot-procgen-dev-{suffix}` |
| Storage Account (main) | `stprocgendev{suffix}` |
| Storage Account (VI) | `stviprocgendev{suffix}` |
| Storage Account (diag) | `stdiagprocgendev{suffix}` |
| Container Registry | `acrprocgendev{suffix}` |
| AI Foundry Hub | `aihub-procgen-dev-{suffix}` (deprecated — CogSvc Project model now) |
| Azure OpenAI | `oai-procgen-dev-{suffix}` |
| Video Indexer | `vi-procgen-dev-{suffix}` |
| Bot Managed Identity | `id-bot-procgen-dev-{suffix}` |
| Entra App Registration | `procgen-web-procgen-dev-{suffix}` |
| Cosmos DB Account | `cosmos-procgen-dev-{suffix}` |

## Blob Storage Layout

### Main Storage Account (`stprocgendev{suffix}`)
| Container | Contents |
|-----------|----------|
| `raw-videos` | Uploaded source videos (`{product-id}/{filename}`) |
| `processed-clips` | Segmented video clips (`{product-id}/{base}-step-{nn}.mp4`) |
| `metadata` | `indexing-jobs/*.json` (VI status), `procedures/*.json` (step data), `transcripts/*.json` (VI transcripts) |

### VI Storage Account (`stviprocgendev{suffix}`)
| Container | Contents |
|-----------|----------|
| `encoded-*` | Video Indexer encoded outputs (auto-created by VI) |
| `input-*` | Video Indexer input copies (auto-created by VI) |

### Diag Storage Account (`stdiagprocgendev{suffix}`)
| Container | Contents |
|-----------|----------|
| `insights-logs-*` | Platform diagnostic logs from Key Vault and Video Indexer |

## GitHub Repository
- Remote: `https://github.com/<your-github-owner>/<your-github-repo>.git`
- Default branch: `main`

## Known Issues / In Progress
- Teams file upload can hang — may need to implement the Teams file consent card flow (`fileConsent/invoke` activity)
- Bot Framework Emulator local testing not yet working (Python 3.14 + msrest deserialization issue)
- See GitHub Issues for tracking

## Coding Conventions
- Python 3.12+ (deployed), 3.14 locally
- All Terraform in `infra/`, backend API in `backend/`, bot in `copilot/`, pipeline in `pipeline/`, frontend in `frontend/`
- Environment variables loaded via `python-dotenv` from `.env` for local dev
- Logging to stdout via Python `logging` module
