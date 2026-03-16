# Procedure Generation — Azure Architecture (Open / Public Networking)

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────────────────────────┐
│                                                                                         │
│   Resource Group: rg-procgen-dev                                                        │
│                                                                                         │
│  ┌──────────────────────────────────────────────────────────────────────────────────┐   │
│  │  USER INTERACTION LAYER                                                          │   │
│  │                                                                                  │   │
│  │   ┌─────────────────────┐          ┌──────────────────────────────────────────┐  │   │
│  │   │  Microsoft Teams    │          │  Web Application                         │  │   │
│  │   │                     │          │  app-frontend-procgen-dev (Frontend SPA, Nginx)   │  │   │
│  │   │  ┌───────────────┐  │          │  app-backend-procgen-dev (Backend API, Python)   │  │   │
│  │   │  │ Teams Channel │  │          │                                          │  │   │
│  │   │  │               │  │          │  ┌────────────┐  ┌───────────────────┐   │  │   │
│  │   │  │ Bot Channel:  │  │  /api/   │  │  React SPA │  │  Python Backend   │   │  │   │
│  │   │  │ MS Teams      │──┼─messages─┼─▶│  (MSAL.js) │  │  (aiohttp)        │   │  │   │
│  │   │  │               │  │          │  │  Entra Auth │  │  ┌─────────────┐  │   │  │   │
│  │   │  └───────────────┘  │          │  └────────────┘  │  │ JWT auth    │  │   │  │   │
│  │   │                     │          │                  │  │ middleware  │  │   │  │   │
│  │   │                     │          │                  │  ├─────────────┤  │   │  │   │
│  │   │                     │          │                  │  │ /clips/*    │  │   │  │   │
│  │   │                     │          │                  │  │ proxy route │  │   │  │   │
│  │   │                     │          │                  │  └─────────────┘  │   │  │   │
│  │   │                     │          │        User-Assigned Managed Identity │  │   │
│  │   └─────────────────────┘          └──────────────────────────────────────────┘  │   │
│  │                                                                                  │   │
│  │   ┌─────────────────────────────┐   ┌────────────────────────────────────────┐   │   │
│  │   │  Bot Service (global)       │   │  Entra ID App Registration            │   │   │
│  │   │  bot-procgen-dev            │   │  procgen-web-{base_name}              │   │   │
│  │   │  Type: UserAssignedMSI      │   │  SPA redirect URIs                    │   │   │
│  │   │  Identity: id-bot-procgen-dev│  │  App Roles: Admin, Reader             │   │   │
│  │   └─────────────────────────────┘   │  API Scope: access_as_user            │   │   │
│  │                                     └────────────────────────────────────────┘   │   │
│  └──────────────────────────────────────────────────────────────────────────────────┘   │
│                                                                                         │
│  ┌──────────────────────────────────────────────────────────────────────────────────┐   │
│  │  AI & AGENT LAYER                                                                │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────────────────────────────────────────────────┐      │   │
│  │   │  AI Services: ai-procgen-dev  (Kind: AIServices)                      │      │   │
│  │   │  Keys disabled (RBAC only), System-Assigned MSI                       │      │   │
│  │   │                                                                       │      │   │
│  │   │   ┌─────────────────────────────────────────────────────────────┐     │      │   │
│  │   │   │  CogSvc Project: aiproj-procgen-dev (child resource)        │     │      │   │
│  │   │   │  Used by bot agent for AI Foundry Agent SDK                 │     │      │   │
│  │   │   └─────────────────────────────────────────────────────────────┘     │      │   │
│  │   │   ┌─────────────────────────────────────────────────────────────┐     │      │   │
│  │   │   │  Deployment: gpt-4o (2024-11-20)                            │     │      │   │
│  │   │   │  SKU: Standard, Capacity: 10                                │     │      │   │
│  │   │   └─────────────────────────────────────────────────────────────┘     │      │   │
│  │   └───────────────────────────────────────────────────────────────────────┘      │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────┐    ┌───────────────────────────────────────┐     │   │
│  │   │  Azure OpenAI (West US)   │    │  Video Indexer                        │     │   │
│  │   │  oai-procgen-dev          │    │  vi-procgen-dev                       │     │   │
│  │   │  Kind: OpenAI             │    │  System-Assigned MSI                  │     │   │
│  │   │  Keys disabled (RBAC only)│    └─────────────┬─────────────────────────┘     │   │
│  │   │  (No model deployments —  │                  │                               │   │
│  │   │   gpt-4o on AI Services)  │                  │                               │   │
│  │   └───────────────────────────┘                  │                               │   │
│  └─────────────────┼────────────────────────────────────────────────────────────────┘   │
│                    │                                                                    │
│  ┌─────────────────┼────────────────────────────────────────────────────────────────┐   │
│  │  PIPELINE AUTOMATION LAYER                                                       │   │
│  │                 │                                                                │   │
│  │   ┌─────────────┼─────────────────────────────────────────────────────────────┐  │   │
│  │   │  Container Apps Environment: cae-procgen-dev                               │  │   │
│  │   │                                                                            │  │   │
│  │   │   ┌───────────────────────────────────────────────────────────────────┐    │  │   │
│  │   │   │  Container Apps Job: job-submit-procgen-dev                       │    │  │   │
│  │   │   │  Image: procgen-pipeline:latest (0.25 CPU / 0.5Gi)                │    │  │   │
│  │   │   │  Mode: submit — uploads to VI, exits                              │    │  │   │
│  │   │   │  Trigger: KEDA azure-blob scaler (raw-videos container)            │    │  │   │
│  │   │   └───────────────────────────────────────────────────────────────────┘    │  │   │
│  │   │                                                                            │  │   │
│  │   │   ┌───────────────────────────────────────────────────────────────────┐    │  │   │
│  │   │   │  Container Apps Job: job-segment-procgen-dev                      │    │  │   │
│  │   │   │  Image: procgen-pipeline:latest (2 CPU / 4Gi)                     │    │  │   │
│  │   │   │  Mode: segment-only — ffmpeg clip extraction                      │    │  │   │
│  │   │   │  Trigger: Manual (started by backend via ARM API)                 │    │  │   │
│  │   │   └───────────────────────────────────────────────────────────────────┘    │  │   │
│  │   └────────────────────────────────────────────────────────────────────────────┘  │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────────────────────────────────────────────────┐      │   │
│  │   │  Event Grid System Topic: evgt-storage-procgen-dev                    │      │   │
│  │   │  Source: Storage Account (Microsoft.Storage.StorageAccounts)           │      │   │
│  │   │  Triggers pipeline on BlobCreated in raw-videos/                      │      │   │
│  │   └───────────────────────────────────────────────────────────────────────┘      │   │
│  │                                                                                  │   │
│  └──────────────────────────────────────────────────────────────────────────────────┘   │
│                                                                                         │
│  ┌──────────────────────────────────────────────────────────────────────────────────┐   │
│  │  DATA LAYER                                                                      │   │
│  │                 ▼                                                                │   │
│  │   ┌───────────────────────────────────────────────────────────┐                  │   │
│  │   │  Main Storage Account: stprocgendev                       │                  │   │
│  │   │  StorageV2 / Standard LRS                                 │                  │   │
│  │   │  Shared keys DISABLED — Entra ID (RBAC) only              │                  │   │
│  │   │                                                           │                  │   │
│  │   │   ┌─────────────────┐ ┌──────────────────┐ ┌──────────┐   │                  │   │
│  │   │   │  raw-videos     │ │  processed-clips │ │ metadata │   │                  │   │
│  │   │   │  (private)      │ │  (private)       │ │ (private)│   │                  │   │
│  │   │   │  Source uploads │ │  Segmented clips │ │ Step JSON│   │                  │   │
│  │   │   └─────────────────┘ └──────────────────┘ └──────────┘   │                  │   │
│  │   └───────────────────────────────────────────────────────────┘                  │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────────────────────────────────────┐                  │   │
│  │   │  VI Storage Account: stviprocgendev                       │                  │   │
│  │   │  Shared keys DISABLED — Entra ID (RBAC) only              │                  │   │
│  │   │  Video Indexer encoded/input containers (auto-created)    │                  │   │
│  │   └───────────────────────────────────────────────────────────┘                  │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────────────────────────────────────┐                  │   │
│  │   │  Diag Storage Account: stdiagprocgendev                   │                  │   │
│  │   │  Shared keys DISABLED — Entra ID (RBAC) only              │                  │   │
│  │   │  Platform diagnostic logs (Key Vault, Video Indexer)      │                  │   │
│  │   └───────────────────────────────────────────────────────────┘                  │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────┐   ┌───────────────────────────┐                  │   │
│  │   │  Cosmos DB (NoSQL)        │   │  Key Vault                │                  │   │
│  │   │  cosmos-procgen-dev       │   │  kv-procgen-dev           │                  │   │
│  │   │  DB: access-control       │   │  Purge protection: off    │                  │   │
│  │   │  Container: product-groups│   └───────────────────────────┘                  │   │
│  │   │  (Entra group mappings)   │                                                  │   │
│  │   └───────────────────────────┘                                                  │   │
│  └──────────────────────────────────────────────────────────────────────────────────┘   │
│                                                                                         │
│  ┌──────────────────────────────────────────────────────────────────────────────────┐   │
│  │  OBSERVABILITY                                                                   │   │
│  │                                                                                  │   │
│  │   ┌───────────────────────────┐     ┌───────────────────────────┐                │   │
│  │   │  Application Insights     │───▶│  Log Analytics Workspace   |               |   │
│  │   │  appi-procgen-dev         │     │  log-procgen-dev          │                │   │
│  │   └───────────────────────────┘     └───────────────────────────┘                │   │
│  └──────────────────────────────────────────────────────────────────────────────────┘   │
│                                                                                         │
└─────────────────────────────────────────────────────────────────────────────────────────┘
```

---

## Identity & Access Control (Entra ID)

The web application uses **Microsoft Entra ID** for user authentication and **Entra group-based access control** for product visibility.

### Authentication Flow

```
   ┌────────────────┐     ┌────────────────────────┐     ┌──────────────────────┐
   │  Browser (SPA)  │     │  Entra ID (login.ms)    │     │  Backend API          │
   │  MSAL.js v3     │     │  App Registration       │     │  JWT Middleware        │
   └──────┬──────────┘     └──────────┬─────────────┘     └──────────┬───────────┘
          │                           │                              │
          │  1. loginRedirect()       │                              │
          │ ─────────────────────────▶│                              │
          │                           │                              │
          │  2. User signs in         │                              │
          │  ◀────────────────────────│                              │
          │     (access token + ID    │                              │
          │      token with roles)    │                              │
          │                           │                              │
          │  3. GET /api/products     │                              │
          │    Authorization: Bearer  │                              │
          │ ────────────────────────────────────────────────────────▶│
          │                           │                              │
          │                           │  4. Validate JWT signature   │
          │                           │     (JWKS from Entra OIDC)   │
          │                           │     Check aud, iss, exp      │
          │                           │     Extract oid, roles,      │
          │                           │     groups                   │
          │                           │                              │
          │  5. Filtered products     │                              │
          │  ◀──────────────────────────────────────────────────────│
          │     (based on user's      │                              │
          │      Entra group          │                              │
          │      memberships)         │                              │
```

### Authorization Model

| Concept | Description |
|---------|-------------|
| **App Roles** | `Admin` (full access, manage group assignments) and `Reader` (view assigned products) |
| **Entra Security Groups** | Products are assigned to Entra ID security groups via the Admin Panel |
| **Filtering** | Readers see only products whose assigned groups overlap with their Entra group memberships |
| **Unassigned Products** | Only visible to Admins (fail-closed) |
| **Users with No Groups** | See no products (fail-closed) |
| **Group Claim** | `groups` claim in JWT (with Graph API fallback for >200 groups) |

### Access Control Data (Cosmos DB)

Product-to-group mappings are stored in Cosmos DB (NoSQL API, serverless):

| Database | Container | Contents |
|----------|-----------|----------|
| `access-control` | `product-groups` | Product ID → list of Entra group IDs |

User group memberships are managed in Entra ID (Azure Portal → Groups), not in this app.

### Entra App Registration

| Setting | Value |
|---------|-------|
| **Display Name** | `procgen-web-{base_name}` |
| **Sign-in Audience** | `AzureADMyOrg` (single tenant) |
| **Application ID URI** | `api://procgen-web-{base_name}` |
| **Exposed API Scope** | `access_as_user` |
| **SPA Redirect URIs** | `https://web-{base_name}.azurewebsites.net/`, `http://localhost:5173/` |
| **App Roles** | Admin (`a1b2c3d4-0001-...`), Reader (`a1b2c3d4-0002-...`) |
| **Assignment Required** | No (`app_role_assignment_required = false`) — any tenant user can sign in; admin/reader distinction is enforced by in-app checks |

### App Registration vs. Enterprise Application (Service Principal)

Terraform creates two related objects in Entra ID — understanding the distinction is important for troubleshooting:

| Entra ID Concept | Terraform Resource | Azure Portal Location | Purpose |
|-----------------|-------------------|----------------------|---------|
| **App Registration** | `azuread_application` | Entra ID → App registrations | The application definition — redirect URIs, API scopes, app roles, required permissions. This is the "blueprint". |
| **Enterprise Application** (Service Principal) | `azuread_service_principal` | Entra ID → Enterprise applications | The instance of the app in your tenant — controls who can sign in, consent status, and role assignments. This is the "instance". |

Every app registration automatically needs a corresponding service principal in the tenant where it will be used. Terraform creates both via `auth.tf`.

**Why this matters:**
- **App role assignments** (Admin, Reader) are added to the **service principal**, not the app registration
- **Admin consent** for Graph API permissions is granted on the **service principal**
- If you search the Azure Portal for your app, it appears in both "App registrations" and "Enterprise applications" — they are different views of the same logical application

### Graph API Permissions

Two types of service principals need Graph API access:

**1. The App Registration's Service Principal** — declared in `required_resource_access`:

| Permission | Type | Purpose |
|-----------|------|---------|
| `Group.Read.All` | Application | Declared so admin consent can be granted; the backend MSI (not this SP) actually calls the API |

**2. Backend App Service's System-Assigned Managed Identity** — granted via `azuread_app_role_assignment`:

| Permission | Type | Purpose |
|-----------|------|---------|
| `Group.Read.All` | Application | List Entra security groups in the Admin Panel's group picker dropdown |
| `User.Read.All` | Application | Resolve user details for access control (Graph API fallback when JWT has >200 groups) |

These are **application permissions** (not delegated) because the backend calls Graph API using its own MSI identity, not on behalf of a signed-in user. They require **admin consent**, which Terraform grants automatically via the `azuread_app_role_assignment` resources pointing to the Microsoft Graph service principal.

> **Deployer requirement:** The person running `terraform apply` must have the **Cloud Application Administrator** or **Privileged Role Administrator** Entra role to create these assignments. If they don't, use `infra/scripts/assign_entra_permissions.sh` as a fallback (run by someone with the required privileges).

### Frontend Auth (MSAL.js)

- `@azure/msal-browser@^3` and `@azure/msal-react@^2` (React 18 compatible)
- Auth config baked into JS bundle via Vite build args: `VITE_ENTRA_CLIENT_ID`, `VITE_ENTRA_TENANT_ID`, `VITE_ENTRA_API_SCOPE`
- When auth is disabled (no client ID), the app renders without login (local dev mode)

### Backend Auth (PyJWT)

- `auth_middleware.py` validates Entra ID v2.0 JWTs on all `/api/*` routes
- JWKS signing keys fetched from Entra OIDC endpoint, cached for 1 hour
- Skips auth for `/api/health`, `/api/messages` (bot), and `/clips/*`
- When `ENTRA_CLIENT_ID` is not set, injects a mock Admin user (local dev mode)

---

## RBAC Role Assignments

All service-to-service authentication uses **Managed Identity + Azure RBAC**. No service keys or SAS tokens.

| Principal                  | Role                                  | Scope                      |
|----------------------------|---------------------------------------|----------------------------|
| **App Service MSI**        | Storage Blob Data Contributor         | Main Storage Account       |
| **App Service MSI**        | Cognitive Services User               | AI Services                |
| **App Service MSI**        | Cognitive Services OpenAI User        | Azure OpenAI               |
| **Video Indexer MSI**      | Storage Blob Data Reader              | Main Storage Account       |
| **Video Indexer MSI**      | Storage Blob Data Contributor         | VI Storage Account         |
| **Pipeline UAMI**          | Storage Blob Data Contributor         | Main Storage Account       |
| **Pipeline UAMI**          | Storage Blob Data Reader              | VI Storage Account         |
| **Pipeline UAMI**          | Cognitive Services OpenAI User        | AI Services                |
| **Pipeline UAMI**          | Contributor                           | Video Indexer              |
| **Pipeline UAMI**          | AcrPull                               | Container Registry         |
| **Bot UAMI**               | Storage Blob Data Contributor         | Main Storage Account       |
| **Bot UAMI**               | Azure AI Developer                    | CogSvc Project             |
| **Bot UAMI**               | Cognitive Services User               | AI Services                |
| **Bot UAMI**               | Key Vault Secrets User                | Key Vault                  |
| **Bot UAMI**               | Contributor                           | Segment ACA Job            |
| **Terraform Deployer**     | Storage Blob Data Owner               | Main Storage Account       |
| **Terraform Deployer**     | Storage Blob Data Owner               | VI Storage Account         |
| **Terraform Deployer**     | Storage Blob Data Owner               | Diag Storage Account       |

---

## Key Vault Access Model

Key Vault uses **RBAC-only authorization** (`enable_rbac_authorization = true`) and does not use access policies.

---

## Data Flow

### Upload Flow

```
                    ┌──────────┐
                    │ Engineer │
                    └────┬─────┘
                         │
            ┌────────────┴────────────┐
            ▼                         ▼
   ┌─────────────────┐      ┌─────────────────┐
   │  Microsoft Teams │      │  Web Application │
   │  (Upload Video)  │      │  (View Procedures)│
   └────────┬─────────┘      └────────▲─────────┘
            │                         │
            ▼                         │
   ┌─────────────────┐                │
   │  Bot Service     │               │
   │  (Teams Agent)   │               │
   │  ┌─────────────┐ │               │
   │  │ Video Format│ │               │
   │  │ Validator   │ │               │
   │  │ (ext+codec) │ │               │
   │  └─────────────┘ │               │
   └────────┬─────────┘               │
            │ (rejected if bad format) │
            ▼                         │
   ┌─────────────────┐                │
   │  Blob Storage    │               │
   │  raw-videos/     │               │
   └──────────────────┘               │
                                      │
```

### Processing Pipeline (Two Container Apps Jobs)

The pipeline uses two right-sized Container Apps Jobs with a callback flow:

```
   ┌──────────────────┐     ┌────────────────────────────────┐
   │  Blob Storage     │     │  Event Grid System Topic       │
   │  raw-videos/      │────▶│  (BlobCreated event)           │
   └──────────────────┘     └───────────┬────────────────────┘
                                        │ 1. KEDA scaler triggers submit job
                                        ▼
                            ┌────────────────────────────────┐
                            │  Submit Job                     │
                            │  job-submit-* (0.25 CPU / 0.5Gi)│
                            │  PIPELINE_MODE=submit           │
                            └───────────┬────────────────────┘
                                        │ 2. Direct-upload to VI with callbackUrl
                                        ▼
                            ┌────────────────────────────────┐
                            │  Video Indexer                  │
                            │  (processes video, extracts     │
                            │   shots, transcript, scenes)    │
                            └───────────┬────────────────────┘
                                        │ 3. VI sends callback on completion
                                        ▼
                            ┌────────────────────────────────┐
                            │  Backend API                    │
                            │  POST /api/pipeline/vi-callback │
                            │  (starts segment job via ARM)   │
                            └───────────┬────────────────────┘
                                        │ 4. ARM API: start segment job
                                        ▼
                            ┌────────────────────────────────┐
                            │  Segment Job                    │
                            │  job-segment-* (2 CPU / 4Gi)    │
                            │  PIPELINE_MODE=segment-only     │
                            └───────────┬────────────────────┘
                                        │
                                   ┌────┴──────────────┐
                                   ▼                   ▼
                            ┌──────────────┐  ┌──────────────┐
                            │ Blob Storage  │  │ Blob Storage  │
                            │ processed-    │  │ metadata/     │
                            │ clips/        │  │ procedures/   │
                            │ (video clips) │  │ (step JSON)   │
                            └──────────────┘  └──────────────┘
```

### Viewing Flow

```
   ┌──────────────────────┐
   │  Browser (React app)  │  1. loginRedirect() → Entra ID
   │  MSAL.js              │  2. Acquire access token (api://...scope)
   └────────┬─────────────┘
            │  GET /api/products (Bearer token)
            ▼
   ┌──────────────────────┐
   │  Python Backend       │  3. Validate JWT (auth_middleware)
   │  app-backend-procgen-dev      │  4. Query Cosmos DB for product group assignments
   └────────┬─────────────┘  5. Filter products by Entra group overlap
            │ GET /clips/{path}
            ▼
   ┌──────────────────────┐
   │  Blob Storage         │  Streams video from processed-clips/
   │  processed-clips/     │  via DefaultAzureCredential
   └──────────────────────┘
```

---

## Resource Summary

| Category         | Count | Resources                                                            |
|------------------|-------|----------------------------------------------------------------------|
| Compute          | 7     | App Service Plan, Backend Web App, Frontend Web App, Bot Service, Container Apps Environment, Submit Job, Segment Job |
| Identity         | 3     | User Assigned MI (Bot), User Assigned MI (Pipeline), Entra App Registration + Service Principal |
| AI               | 4     | AI Services (+CogSvc Project), OpenAI, GPT-4o Deployment            |
| Video            | 1     | Video Indexer                                                        |
| Storage          | 8     | 3 Storage Accounts (main + VI + diag) + 3 Containers + Cosmos DB Account + 1 Database |
| Events           | 1     | Event Grid System Topic (storage)                                    |
| Security         | 1     | Key Vault                                                            |
| Observability    | 5     | Application Insights, Log Analytics, 3 Diagnostic Settings (KV→storage, App Service→LAW, VI→storage) |
| Channels         | 1     | Teams Bot Channel                                                    |
| RBAC Assignments | n/a   | See table above                                                      |
| **Total**        | **n/a**|                                                                     |

---

## Processing Pipeline

The video processing pipeline (`pipeline/`) runs as **two Azure Container Apps Jobs** with right-sized resources:

| Stage | Description | Input | Output | ACA Job |
|-------|-------------|-------|--------|---------|
| **Submission** | Scans `raw-videos` container, submits new videos to Azure Video Indexer via direct-upload (SAS-free) with a callback URL | Raw video blobs | `metadata/indexing-jobs/*.json` manifests | `job-submit-*` (0.25 CPU, 0.5Gi, 5 min timeout) |
| **Callback** | Video Indexer calls backend `/api/pipeline/vi-callback` on completion. Backend starts the segment job via ARM API | VI callback (`?id={videoId}&state=Processed`) | Segment job execution | N/A (backend) |
| **Segmentation** | Downloads raw video, extracts step ranges from VI insights (shots + transcript), splices clips with ffmpeg | Completed manifests + raw video | `processed-clips/{product}/*.mp4` + `metadata/procedures/{product}.json` | `job-segment-*` (2 CPU, 4Gi, 1 hr timeout) |

### Pipeline modes

The `pipeline_entrypoint.py` supports three modes via `PIPELINE_MODE` env var:

| Mode | Behavior |
|------|----------|
| `submit` | Submit videos to VI with callback URL, then exit (no polling) |
| `segment-only` | Skip submission, run segmentation on completed VI jobs only |
| `full` | Full pipeline: submit → poll → segment (for local dev / debugging) |

### Key implementation details

- **Container**: `pipeline/Dockerfile` — `python:3.12-slim` + `ffmpeg`, minimal dependencies
- **Two jobs**: Submit job (lightweight, KEDA-triggered) and Segment job (CPU-heavy, manually triggered by backend)
- **Shared identity**: Both jobs use the same `id-pipeline-*` managed identity and container image
- **Trigger**: Event Grid `BlobCreated` → KEDA azure-blob scaler → Submit Job
- **Callback flow**: VI completes → POST to backend → backend starts Segment Job via ARM API
- **Ingest mode**: `direct-upload` (default) — reads blob bytes via RBAC and uploads directly to Video Indexer, no SAS tokens
- **State endpoint**: Uses `/Videos/{id}/Index` instead of `/Videos/{id}` due to a Video Indexer API quirk where the bare endpoint returns 404
- **Step extraction**: Derives step boundaries from Video Indexer insights (shots, scenes, and transcript segments)
- **Clip generation**: Uses `ffmpeg` (libx264/veryfast/crf23) to extract segments from the source video
- **Idempotent**: Skips already-submitted videos and already-segmented procedures on re-run
- **ARM SDK**: Uses `azure-identity` + `aiohttp` for ARM API calls (replaced `az rest` CLI dependency)

### Backend clip proxy

The web backend (`app.py`) includes a `/clips/{path}` route that proxies video requests to the `processed-clips` blob container using `DefaultAzureCredential`. This keeps blob storage private (no public access) while allowing the browser to play videos without Azure AD credentials.
