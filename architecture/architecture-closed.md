# Procedure Generation — Azure Architecture (Closed / Private Networking)

## Architecture Overview

This variant deploys the same application with **private networking**. All PaaS resources are locked behind private endpoints inside a VNet. End users access the frontend via **Azure Front Door Premium**, which connects to the frontend App Service over a Private Link. The backend API is publicly accessible (protected by Entra ID JWT auth) so Event Grid webhooks can reach it. A developer VM with Azure Bastion provides portal/management access to private resources.

```
┌──────────────────────────────────────────────────────────────────────────────────────────────┐
│                                                                                              │
│   Resource Group: rg-procgen-dev                                                             │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  VNet: vnet-procgen-dev  (10.0.0.0/16)                                                │  │
│  │                                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  snet-app-services (10.0.1.0/24)  [delegated: Microsoft.Web/serverFarms]        │  │  │
│  │  │  NSG: nsg-app-services  (Allow VNet out, scoped service-tag out,                │  │  │
│  │  │                           Allow HTTPS/443 Internet out, Deny other Internet out)  │  │  │
│  │  │                                                                                  │  │  │
│  │  │  ┌────────────────────────┐  ┌─────────────────────────┐  ┌──────────────────┐  │  │  │
│  │  │  │  app-backend-*         │  │  app-frontend-*          │  │  app-copilot-*    │  │  │  │
│  │  │  │  Python aiohttp API    │  │  React SPA (Nginx)       │  │  Teams Bot        │  │  │  │
│  │  │  │  System MSI            │  │  System MSI              │  │  System + Bot MSI │  │  │  │
│  │  │  │  public_access: YES    │  │  public_access: NO       │  │  public_access:YES│  │  │  │
│  │  │  │  (JWT protected)       │  │  (Front Door only)       │  │  (Bot Fwk auth)   │  │  │  │
│  │  │  │  vnet_route_all: true  │  │  vnet_route_all: true    │  │  vnet_route_all:  │  │  │  │
│  │  │  │                        │  │                           │  │  true              │  │  │  │
│  │  │  └────────────────────────┘  └─────────────────────────┘  └──────────────────┘  │  │  │
│  │  └──────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  snet-private-endpoints (10.0.2.0/24)                                            │  │  │
│  │  │  NSG: nsg-pe  (Allow VNet in, Deny all other in)                                 │  │  │
│  │  │                                                                                  │  │  │
│  │  │  11 Private Endpoints:                                                           │  │  │
│  │  │  ┌─────────────┐ ┌──────────────┐ ┌──────────────┐ ┌───────────────────────┐    │  │  │
│  │  │  │ pe-st-main   │ │ pe-st-vi     │ │ pe-st-diag   │ │ pe-kv                 │    │  │  │
│  │  │  │ (blob)       │ │ (blob)       │ │ (blob)       │ │ (vault)               │    │  │  │
│  │  │  └─────────────┘ └──────────────┘ └──────────────┘ └───────────────────────┘    │  │  │
│  │  │  ┌─────────────┐ ┌──────────────┐ ┌──────────────────────────────────────┐      │  │  │
│  │  │  │ pe-cosmos    │ │ pe-acr       │ │ pe-ai  (cognitive + ai_services)     │      │  │  │
│  │  │  │ (Sql)        │ │ (registry)   │ │ pe-oai (openai)                     │      │  │  │
│  │  │  └─────────────┘ └──────────────┘ └──────────────────────────────────────┘      │  │  │
│  │  │  ┌──────────────────────────┐                                                    │  │  │
│  │  │  │ pe-app-backend           │                                                    │  │  │
│  │  │  │ pe-app-frontend          │                                                    │  │  │
│  │  │  │ pe-app-copilot (sites)   │                                                    │  │  │
│  │  │  └──────────────────────────┘                                                    │  │  │
│  │  └──────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  snet-container-apps (10.0.4.0/23)  [delegated: Microsoft.App/environments]     │  │  │
│  │  │                                                                                  │  │  │
│  │  │  ┌────────────────────────────────────────────────────────────────────────────┐  │  │  │
│  │  │  │  Container Apps Environment: cae-procgen-dev                               │  │  │  │
│  │  │  │  internal_load_balancer_enabled: true (no public IP)                       │  │  │  │
│  │  │  │                                                                            │  │  │  │
│  │  │  │  ┌──────────────────────────────┐  ┌────────────────────────────────────┐  │  │  │  │
│  │  │  │  │ job-submit-*                  │  │ job-segment-*                      │  │  │  │  │
│  │  │  │  │ 0.25 CPU / 0.5Gi             │  │ 2 CPU / 4Gi                        │  │  │  │  │
│  │  │  │  │ Mode: submit                 │  │ Mode: segment-only                 │  │  │  │  │
│  │  │  │  │ Identity: id-pipeline-*      │  │ Identity: id-pipeline-*            │  │  │  │  │
│  │  │  │  └──────────────────────────────┘  └────────────────────────────────────┘  │  │  │  │
│  │  │  └────────────────────────────────────────────────────────────────────────────┘  │  │  │
│  │  └──────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  AzureBastionSubnet (10.0.5.0/26)                                                │  │  │
│  │  │  NSG: nsg-bastion  (Azure-required Bastion rules)                               │  │  │
│  │  │                                                                                  │  │  │
│  │  │  ┌────────────────────────────────────────────────────────────────────────────┐  │  │  │
│  │  │  │  Azure Bastion: bastion-procgen-dev                                        │  │  │  │
│  │  │  │  SKU: Basic, Public IP: pip-bastion-*                                      │  │  │  │
│  │  │  │  (secure RDP/SSH access to dev VM — no public IP on VM)                    │  │  │  │
│  │  │  └────────────────────────────────────────────────────────────────────────────┘  │  │  │
│  │  └──────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌──────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  snet-devvm (10.0.7.0/24)                                                        │  │  │
│  │  │  NSG: nsg-devvm  (Allow Bastion RDP in TCP/3389, Deny all other in)              │  │  │
│  │  │                                                                                  │  │  │
│  │  │  ┌────────────────────────────────────────────────────────────────────────────┐  │  │  │
│  │  │  │  Developer VM: devvm  (Windows 11, Standard_D4s_v5)                        │  │  │  │
│  │  │  │  No public IP — access via Bastion only                                    │  │  │  │
│  │  │  │  NAT Gateway for outbound internet (az login, installs)                    │  │  │  │
│  │  │  │  Can reach all private endpoints in VNet                                   │  │  │  │
│  │  │  └────────────────────────────────────────────────────────────────────────────┘  │  │  │
│  │  └──────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  8 Private DNS Zones (all linked to VNet):                                             │  │
│  │  ┌───────────────────────────────────────────────────────────────────────────────┐ │  │
│  │  │ privatelink.blob.core.windows.net      privatelink.vaultcore.azure.net           │ │  │
│  │  │ privatelink.documents.azure.com        privatelink.azurecr.io                    │ │  │
│  │  │ privatelink.cognitiveservices.azure.com privatelink.openai.azure.com             │ │  │
│  │  │ privatelink.azurewebsites.net          privatelink.services.ai.azure.com        │ │  │
│  │  └───────────────────────────────────────────────────────────────────────────────────┘ │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  AI & AGENT LAYER  (all behind private endpoints, AzureServices bypass enabled)       │  │
│  │                                                                                        │  │
│  │  ┌────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  AI Services                                                                  │  │  │
│  │  │  ai-procgen-dev (Kind: AIServices, East US 2)                                 │  │  │
│  │  │  public_access: NO                                                            │  │  │
│  │  │  network_acls: Deny + AzureServices bypass                                   │  │  │
│  │  │  Keys disabled (RBAC only)                                                    │  │  │
│  │  │  PE: pe-ai-* (cognitive + services.ai.azure.com)                              │  │  │
│  │  │                                                                                │  │  │
│  │  │  ┌───────────────────────────────────────────────────────────────────────┐    │  │  │
│  │  │  │  CogSvc Project: aiproj-procgen-dev (child resource)                  │    │  │  │
│  │  │  │  Used by bot agent for AI Foundry Agent SDK                           │    │  │  │
│  │  │  └───────────────────────────────────────────────────────────────────────┘    │  │  │
│  │  │  ┌───────────────────────────────────────────────────────────────────────┐    │  │  │
│  │  │  │  Deployment: gpt-4o (2024-11-20)                                      │    │  │  │
│  │  │  │  SKU: Standard, Capacity: 10                                          │    │  │  │
│  │  │  └───────────────────────────────────────────────────────────────────────┘    │  │  │
│  │  └────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌────────────────────────────────┐  ┌──────────────────────────────────────────────┐  │  │
│  │  │  Azure OpenAI (West US)         │  │  Video Indexer                                │  │  │
│  │  │  oai-procgen-dev                │  │  vi-procgen-dev                                │  │  │
│  │  │  Kind: OpenAI                   │  │  System MSI                                    │  │  │
│  │  │  public_access: NO              │  │  (No PE support — uses                         │  │  │
│  │  │  network_acls:                  │  │   AzureServices bypass on                      │  │  │
│  │  │    default_action: Deny         │  │   VI storage)                                  │  │  │
│  │  │    bypass: AzureServices        │  └──────────────────────────────────────────────┘  │  │
│  │  │  Keys disabled (RBAC only)      │                                                    │  │
│  │  │  PE: pe-oai-* (openai)          │                                                    │  │
│  │  │  (No model deployments —        │                                                    │  │
│  │  │   gpt-4o moved to AI Services)  │                                                    │  │
│  │  └────────────────────────────────┘                                                    │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  DATA LAYER  (all behind private endpoints, no public access)                         │  │
│  │                                                                                        │  │
│  │  ┌─────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  Main Storage: stprocgendev       │  VI Storage: stviprocgendev                 │  │  │
│  │  │  StorageV2 / Standard LRS         │  StorageV2 / Standard LRS                   │  │  │
│  │  │  TLS 1.2 min                      │  TLS 1.2 min                                │  │  │
│  │  │  Shared keys DISABLED             │  Shared keys ENABLED (VI requires it)        │  │  │
│  │  │  public_access: NO                │  network_rules: Deny + AzureServices bypass  │  │  │
│  │  │  PE: pe-st-main-* (blob)          │  PE: pe-st-vi-* (blob)                       │  │  │
│  │  │                                   │                                               │  │  │
│  │  │  ┌──────────┐ ┌──────────┐ ┌────┐│                                               │  │  │
│  │  │  │raw-videos│ │processed-│ │meta││  ┌──────────────┐ ┌──────────────┐             │  │  │
│  │  │  │          │ │clips     │ │data││  │encoded-*     │ │input-*       │             │  │  │
│  │  │  └──────────┘ └──────────┘ └────┘│  │(auto-created)│ │(auto-created)│             │  │  │
│  │  │                                   │  └──────────────┘ └──────────────┘             │  │  │
│  │  └─────────────────────────────────────────────────────────────────────────────────┘  │  │
│  │                                                                                        │  │
│  │  ┌─────────────────────────────────┐  ┌──────────────────────────────────────────┐    │  │
│  │  │  Diag Storage: stdiagprocgendev  │  │  Cosmos DB (NoSQL, serverless)            │    │  │
│  │  │  network_rules: Deny +           │  │  cosmos-procgen-dev                       │    │  │
│  │  │    AzureServices bypass          │  │  public_access: NO                        │    │  │
│  │  │  PE: pe-st-diag-* (blob)         │  │  local_auth: DISABLED                     │    │  │
│  │  │  (diagnostic logs)               │  │  PE: pe-cosmos-* (Sql)                    │    │  │
│  │  └─────────────────────────────────┘  │  DB: access-control                       │    │  │
│  │                                        │  Container: product-groups                │    │  │
│  │                                        └──────────────────────────────────────────┘    │  │
│  │                                                                                        │  │
│  │  ┌─────────────────────────────────┐  ┌──────────────────────────────────────────┐    │  │
│  │  │  Key Vault                       │  │  Container Registry                       │    │  │
│  │  │  kv-procgen-dev                  │  │  acrprocgendev (Premium SKU)              │    │  │
│  │  │  public_access: NO               │  │  public_access: NO                        │    │  │
│  │  │  RBAC auth only                  │  │  AzureServices bypass enabled             │    │  │
│  │  │  purge_protection: true           │  │  Deny + AzureServices bypass              │    │  │
│  │  │  PE: pe-kv-* (vault)             │  │  PE: pe-acr-* (registry)                  │    │  │
│  │  └─────────────────────────────────┘  └──────────────────────────────────────────┘    │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  IDENTITY & AUTH                                                                       │  │
│  │                                                                                        │  │
│  │  ┌───────────────────────────────────┐  ┌────────────────────────────────────────────┐│  │
│  │  │  Bot Service (global)              │  │  Entra ID App Registration                 ││  │
│  │  │  bot-procgen-dev                   │  │  procgen-web-{base_name}                   ││  │
│  │  │  Type: UserAssignedMSI             │  │  SPA redirect URIs (azurewebsites +        ││  │
│  │  │  Identity: id-bot-procgen-dev      │  │    localhost)                               ││  │
│  │  │  (No PE support — global resource) │  │  App Roles: Admin, Reader                  ││  │
│  │  └───────────────────────────────────┘  │  API Scope: access_as_user                  ││  │
│  │                                          │  group_membership_claims: SecurityGroup     ││  │
│  │  ┌───────────────────────────────────┐  └────────────────────────────────────────────┘│  │
│  │  │  Managed Identities                │                                                │  │
│  │  │  • id-bot-* (User Assigned)         │                                                │  │
│  │  │  • id-pipeline-* (User Assigned)    │                                                │  │
│  │  │  • Backend MSI (System Assigned)    │                                                │  │
│  │  │  • Copilot MSI (System Assigned)    │                                                │  │
│  │  └───────────────────────────────────┘                                                 │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  OBSERVABILITY                                                                         │  │
│  │                                                                                        │  │
│  │  ┌───────────────────────────┐   ┌───────────────────────────┐                         │  │
│  │  │  Application Insights     │──▶│  Log Analytics Workspace   │                         │  │
│  │  │  appi-procgen-dev         │   │  log-procgen-dev           │                         │  │
│  │  └───────────────────────────┘   └───────────────────────────┘                         │  │
│  │                                                                                        │  │
│  │  Diagnostic Settings:                                                                  │  │
│  │  • Key Vault → Diag Storage (AuditEvent + AllMetrics)                                  │  │
│  │  • Backend App Service → Log Analytics (HTTPLogs, ConsoleLogs, AppLogs)                │  │
│  │  • Frontend App Service → Log Analytics (HTTPLogs, ConsoleLogs, AppLogs)               │  │
│  │  • Copilot App Service → Log Analytics (HTTPLogs, ConsoleLogs, AppLogs)                │  │
│  │  • Video Indexer → Diag Storage (Audit)                                                │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────────────────────┐  │
│  │  PIPELINE AUTOMATION                                                                   │  │
│  │                                                                                        │  │
│  │  ┌─────────────────────────────────────────────────────────────────────────────────┐  │  │
│  │  │  Event Grid System Topic: evgt-storage-procgen-dev                              │  │  │
│  │  │  Source: Main Storage (BlobCreated on raw-videos/)                               │  │  │
│  │  │  Subscription → Backend webhook: /api/pipeline/blob-created                     │  │  │
│  │  └─────────────────────────────────────────────────────────────────────────────────┘  │  │
│  └────────────────────────────────────────────────────────────────────────────────────────┘  │
│                                                                                              │
└──────────────────────────────────────────────────────────────────────────────────────────────┘
```

---

## Key Differences from Open Architecture

| Aspect | Open | Closed |
|--------|------|--------|
| **VNet** | None | `10.0.0.0/16` with 5 subnets |
| **Private Endpoints** | None | 11 PEs across 8 DNS zones |
| **Storage** | Public access | Main: PE only, VI/Diag: Deny + AzureServices bypass, TLS 1.2 min |
| **Cosmos DB** | Public access | PE only, local auth disabled |
| **Key Vault** | Public access | PE only, purge protection enabled |
| **AI Services / OpenAI** | Public access | PE only + `network_acls { bypass = "AzureServices" }` |
| **AI Foundry** | Public access | CogSvc Project (child of AI Services, no separate PE) |
| **ACR** | Basic SKU | Premium SKU (PE required), Deny + AzureServices bypass |
| **Container Apps Env** | External | Internal (no public IP, VNet-injected) |
| **App Services** | All public | Frontend private (Front Door only); Backend public (JWT); Copilot public (Bot Fwk) |
| **Management Access** | Direct | Azure Bastion → dev VM (no public IP on VM) |
| **NSGs** | None | 4 NSGs (app-services, private-endpoints, dev-vm, bastion) |
| **NAT Gateway** | None | On dev-vm subnet for outbound internet |
| **Front Door** | N/A | Premium with Private Link origin (frontend only) |

---

## Network Security Model

### Inbound Traffic

```
  ┌──────────────┐
  │   Internet    │
  └──────┬───────┘
         │
    ┌────┴───────────────────────────────────────────────────────────────────────┐
    │                                                                             │
    ▼                    ▼                          ▼                    ▼         │
  ┌───────────────┐  ┌──────────────────┐  ┌──────────────────┐  ┌─────────────┐ │
  │ Front Door     │  │ Backend App Svc   │  │ Copilot App Svc  │  │ Azure Bastion│ │
  │ Premium (edge) │  │ public_access: YES│  │ public_access:YES│  │ pip-bastion-*│ │
  │ HTTPS only     │  │ JWT middleware    │  │ Bot Fwk auth    │  │ (RDP to VM)  │ │
  └──────┬────────┘  └────────┬─────────┘  └────────┬─────────┘  └──────┬──────┘ │
         │Private Link        │                      │                   │        │
         ▼                    │                      │                   │        │
  ┌──────────────────┐        │                      │                   │        │
  │ Frontend App Svc  │        │  vnet_route_all      │  vnet_route_all   │        │
  │ public_access: NO │        │                      │                   │        │
  │ FD Private Link   │        │                      │                   │        │
  │ IP + FDID restrict│        │                      │                   │        │
  └────────┬──────────┘        │                      │                   │        │
           │  vnet_route_all   │                      │                   │        │
           ▼                   ▼                      ▼                   ▼        │
  ┌──────────────────────────────────────────────────────────────────────┐         │
  │  VNet: 10.0.0.0/16                                                  │         │
  │                                                                      │         │
  │  All backend resources accessible only via private endpoints         │         │
  │  (Storage, Cosmos, Key Vault, AI Services, OpenAI, ACR)             │         │
  └──────────────────────────────────────────────────────────────────────┘         │
                                                                                   │
  NSG outbound: Allow VNet, AzureCloud:443, AAD:443, AzureMonitor:443,            │
                ACR:443, HTTPS Internet:443 → Deny all other Internet             │
  ─────────────────────────────────────────────────────────────────────────────────┘
```

### Service-to-Service Communication

All service-to-service communication uses **Managed Identity + Azure RBAC** through private endpoints. No service keys, no SAS tokens, no shared secrets.

```
  App Services ──(VNet integration)──▶ Private Endpoints ──▶ PaaS Resources
       │                                                          │
       └── vnet_route_all = true                                  │
           (all outbound traffic goes                             │
            through VNet, hits PEs)                               │
                                                                  │
  Container Apps ──(VNet-injected)───▶ Private Endpoints ──▶ PaaS Resources
       │
       └── internal_load_balancer = true
           (no public IP)
```

### AzureServices Bypass

Some resources allow Azure trusted first-party services to bypass the firewall. This is necessary for:
- **Video Indexer** → VI Storage (VI has no PE support)
- **Platform diagnostics** → Diag Storage
- **ACR Tasks** → ACR (remote image builds)

---

## Private Endpoint Map

| # | Private Endpoint | Target Resource | Subresource | Private DNS Zone |
|---|-----------------|-----------------|-------------|------------------|
| 1 | `pe-st-main-*` | Main Storage Account | `blob` | `privatelink.blob.core.windows.net` |
| 2 | `pe-st-vi-*` | VI Storage Account | `blob` | `privatelink.blob.core.windows.net` |
| 3 | `pe-st-diag-*` | Diag Storage Account | `blob` | `privatelink.blob.core.windows.net` |
| 4 | `pe-kv-*` | Key Vault | `vault` | `privatelink.vaultcore.azure.net` |
| 5 | `pe-cosmos-*` | Cosmos DB | `Sql` | `privatelink.documents.azure.com` |
| 6 | `pe-acr-*` | Container Registry | `registry` | `privatelink.azurecr.io` |
| 7 | `pe-ai-*` | AI Services (+CogSvc Project) | `account` | `privatelink.cognitiveservices.azure.com` + `privatelink.services.ai.azure.com` |
| 8 | `pe-oai-*` | Azure OpenAI | `account` | `privatelink.openai.azure.com` |
| 9 | `pe-app-backend-*` | Backend App Service | `sites` | `privatelink.azurewebsites.net` |
| 10 | `pe-app-frontend-*` | Frontend App Service | `sites` | `privatelink.azurewebsites.net` |
| 11 | `pe-app-copilot-*` | Copilot App Service | `sites` | `privatelink.azurewebsites.net` |

---

## Public Access Summary

| Resource | Public Access | Protection |
|----------|:------------:|------------|
| **Front Door** | **Yes** | Azure-managed edge, HTTPS only |
| Frontend App Service | No | Private Link from Front Door only (IP + X-Azure-FDID restriction) |
| Backend App Service | **Yes** | JWT middleware (Entra ID tokens) |
| Copilot App Service | **Yes** | Bot Framework MSI token validation |
| Azure Bastion | **Yes** | Azure-managed, Entra auth |
| Main Storage | No | PE only |
| VI Storage | Deny + bypass | AzureServices (for Video Indexer) |
| Diag Storage | Deny + bypass | AzureServices (for diagnostics) |
| Key Vault | No | PE only, purge protection enabled |
| Cosmos DB | No | PE only, local auth disabled |
| AI Services | No | PE + AzureServices bypass |
| Azure OpenAI | No | PE + AzureServices bypass |
| ACR | No | PE + Deny + AzureServices bypass |
| Video Indexer | N/A | No PE support (uses MSI + bypass) |
| Bot Service | N/A | Global resource (no PE support) |

---

## Identity & Access Control (Entra ID)

The web application uses **Microsoft Entra ID** for user authentication and **Entra group-based access control** for product visibility. This section is identical to the open variant except where noted (Front Door redirect URI, `closed-` identifier URI prefix).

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

> **Closed variant note:** In the closed architecture, the browser accesses the frontend via **Front Door** (not the App Service URL directly). The auth flow is the same — the Front Door hostname is registered as an additional SPA redirect URI.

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
| **Application ID URI** | `api://procgen-web-closed-{base_name}` (uses `closed-` prefix to avoid collision with the open variant) |
| **Exposed API Scope** | `access_as_user` |
| **SPA Redirect URIs** | `https://app-frontend-{base_name}.azurewebsites.net/`, `https://{front-door-endpoint}/`, `http://localhost:5173/` |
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

| Principal | Role | Scope |
|-----------|------|-------|
| **Backend MSI** | Storage Blob Data Contributor | Main Storage |
| **Backend MSI** | Cognitive Services User | AI Services |
| **Backend MSI** | Cognitive Services OpenAI User | Azure OpenAI |
| **Backend MSI** | Cosmos DB Built-in Data Contributor | Cosmos DB |
| **Backend MSI** | AcrPull | ACR |
| **Backend MSI** | Contributor | Submit + Segment Jobs |
| **Bot UAI** | Storage Blob Data Contributor | Main Storage |
| **Bot UAI** | Azure AI Developer | CogSvc Project |
| **Bot UAI** | Cognitive Services User | AI Services |
| **Bot UAI** | Key Vault Secrets User | Key Vault |
| **Bot UAI** | Contributor | Segment Job |
| **Pipeline UAI** | Storage Blob Data Contributor | Main Storage |
| **Pipeline UAI** | Storage Blob Data Reader | VI Storage |
| **Pipeline UAI** | Cognitive Services OpenAI User | AI Services |
| **Pipeline UAI** | Contributor | Video Indexer |
| **Pipeline UAI** | AcrPull | ACR |
| **Video Indexer MSI** | Storage Blob Data Reader | Main Storage |
| **Video Indexer MSI** | Storage Blob Data Contributor | VI Storage |
| **Frontend MSI** | AcrPull | ACR |
| **Copilot MSI** | AcrPull | ACR |
| **Deployer** | Storage Blob Data Owner | All 3 Storage Accounts |
| **Deployer** | Key Vault Administrator | Key Vault |
| **Deployer** | Cosmos DB Built-in Data Contributor | Cosmos DB |

---

## Data Flow

### Upload Flow

Same as Open architecture — see [architecture-open.md](architecture-open.md#data-flow). Key difference: Bot uploads to Main Storage via **private endpoint** (VNet-integrated App Service).

### Processing Pipeline

Same two-job architecture as Open — see [architecture-open.md](architecture-open.md#processing-pipeline). Key differences:
- Container Apps Environment is **internal** (VNet-injected, no public IP)
- Jobs access storage via **private endpoints**
- Event Grid webhook targets the **public** backend URL

### Viewing Flow

Same as Open — see [architecture-open.md](architecture-open.md#data-flow). Key difference: Backend proxies clips from storage via **private endpoint**.

---

## Resource Summary

| Category | Count | Resources |
|----------|-------|-----------|
| Networking | 10 | VNet, 5 Subnets, 4 NSGs |
| Private Endpoints | 11 | See PE Map above |
| Private DNS Zones | 8 | See PE Map above |
| Compute | 9 | App Service Plan, 3 Web Apps, CAE, 2 Jobs, Bastion, Dev VM |
| Identity | 3 | Bot UAI, Pipeline UAI, Entra App Registration + Service Principal |
| AI | 4 | AI Services (+CogSvc Project), OpenAI, GPT-4o Deployment |
| Video | 1 | Video Indexer |
| Storage | 8 | 3 Storage Accounts + 3 Containers + Cosmos DB Account + 1 Database |
| Events | 1 | Event Grid System Topic (storage) |
| Security | 1 | Key Vault (purge protection enabled) |
| Observability | 7 | App Insights, Log Analytics, 5 Diagnostic Settings |
| Channels | 1 | Teams Bot Channel |
| CDN / Edge | 1 | Front Door Premium (Private Link origin to frontend) |
| RBAC Assignments | ~24 | See table above |
