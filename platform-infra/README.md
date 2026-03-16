# Platform Infrastructure

Developer platform resources that sit alongside, but are independent of, the application infrastructure in `infra/`. This Terraform root manages:

- **Windows 11 Dev VM** — with Azure Bastion, NAT Gateway, NSG, and Key Vault (always deployed)
- **Azure Container Registry** — for building and storing Docker images (always deployed)
- **Self-hosted GitHub Actions Runner** — containerized runner on ACI (optional, gated by `deploy_runner`)

These resources have their own resource group, Terraform state, and lifecycle. They are deployed once per team/org and peered to the application VNet as needed.

## Prerequisites

- Azure CLI authenticated: `az login`
- Terraform >= 1.5.0
- Owner or Contributor + User Access Administrator role on the subscription

## Quick Start

```bash
cd platform-infra

# 1. Set your subscription ID in the env file
vim env/dev.tfvars

# 2. Initialize and deploy
terraform init -backend-config="env/dev.backend.hcl"  # or just: terraform init (for local state)
terraform plan  -var-file="env/dev.tfvars"
terraform apply -var-file="env/dev.tfvars"
```

Environment-specific variable files live in `env/`:

| File | Purpose |
|------|---------|
| `env/dev.tfvars` | Dev environment (default VM size, runner optional) |
| `env/dev.backend.hcl` | Dev remote state config (populate after creating backend storage) |
| `env/prod.tfvars` | Prod environment (larger VM, runner enabled) |
| `env/prod.backend.hcl` | Prod remote state config (populate after creating backend storage) |

## Variables

### Required

| Variable | Description |
|----------|-------------|
| `subscription_id` | Azure subscription ID |
| `resource_name_suffix` | Suffix for resource names (e.g. `procgen-dev`) |

### Optional (Dev VM)

| Variable | Default | Description |
|----------|---------|-------------|
| `resource_group_name` | `rg-devvm` | Resource group name |
| `location` | `westus2` | Azure region |
| `vnet_address_space` | `10.1.0.0/16` | VNet CIDR (must not overlap with peered VNets) |
| `devvm_subnet_prefix` | `10.1.1.0/24` | Dev VM subnet CIDR |
| `bastion_subnet_prefix` | `10.1.2.0/26` | Bastion subnet CIDR |
| `vm_size` | `Standard_D4s_v5` | VM size |
| `admin_username` | `devadmin` | VM admin username |
| `os_disk_size_gb` | `256` | OS disk size |

### Optional (Self-Hosted Runner)

| Variable | Default | Description |
|----------|---------|-------------|
| `deploy_runner` | `false` | Set `true` to deploy the GitHub Actions runner |
| `acr_name` | `acrplatformprocgen` | ACR name (must be globally unique) |
| `runner_image` | `gh-runner:latest` | Runner container image name in ACR |
| `github_owner` | `""` | GitHub org or user |
| `github_repo` | `""` | GitHub repository name |
| `runner_token` | `""` | Runner registration token (expires after 1 hour) |
| `runner_name` | `procgen-aci-runner` | Display name in GitHub Actions |
| `runner_count` | `1` | Number of runner container instances |

## Deploying the Self-Hosted Runner

The runner is an Ubuntu container (defined in `runner/Dockerfile`) with Azure CLI, Node.js 20, Python 3.12, Docker CLI, and ffmpeg pre-installed. It registers itself with GitHub on startup and deregisters on shutdown.

### 1. Build the runner image

```bash
ACR_NAME=$(terraform output -raw acr_name)

az acr build \
  --registry "$ACR_NAME" \
  --image gh-runner:latest \
  runner/
```

### 2. Get a runner registration token

Generate a token from GitHub (valid for 1 hour):

```bash
# Via GitHub API (requires a PAT with admin:org or repo scope)
curl -s -X POST \
  -H "Authorization: token <GITHUB_PAT>" \
  https://api.github.com/repos/<your-github-owner>/<your-github-repo>/actions/runners/registration-token \
  | jq -r .token
```

Or go to **Settings → Actions → Runners → New self-hosted runner** in the GitHub repo to copy a token.

### 3. Deploy with the token

```bash
terraform apply -var 'deploy_runner=true' -var 'runner_token=<TOKEN>'
```

> **Note:** Pass the token via `-var` rather than putting it in `terraform.tfvars` — it expires after 1 hour and is sensitive.

### 4. Verify

Go to **Settings → Actions → Runners** in the GitHub repository. The runner should appear as **online** with the name `procgen-aci-runner`.

## VNet Peering

To give the dev VM access to private-endpoint-protected resources in the application VNet, peer the two VNets and link the private DNS zones:

```bash
bash platform-infra/scripts/peer_vnets.sh \
  --target-rg rg-procgen-dev-<suffix> \
  --devvm-rg rg-devvm
```

This creates bidirectional VNet peering and links all `privatelink.*` DNS zones from the app resource group to the dev VM VNet.

## Outputs

| Output | Description |
|--------|-------------|
| `resource_group_name` | Platform resource group name |
| `vnet_name` / `vnet_id` | Dev VM VNet (for peering) |
| `vm_name` | Windows VM name (connect via Bastion) |
| `vm_admin_username` | VM admin username |
| `vm_admin_password` | VM admin password (sensitive — stored in Key Vault) |
| `key_vault_name` | Key Vault holding the VM password |
| `acr_login_server` / `acr_name` | ACR for container images |
| `runner_identity_id` | Runner managed identity (if deployed) |
| `runner_container_group_names` | ACI container group names (if deployed) |

## Connecting to the Dev VM

```bash
# Get the password from Key Vault
az keyvault secret show \
  --vault-name $(terraform output -raw key_vault_name) \
  --name vm-admin-password \
  --query value -o tsv

# Connect via Azure Bastion in the portal:
# Portal → Virtual Machines → <vm_name> → Connect → Bastion
```
