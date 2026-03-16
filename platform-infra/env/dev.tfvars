# Platform Infrastructure (Dev)
# Dev VM, ACR, and optional self-hosted GitHub Actions runner.
#
# Usage:
#   cd platform-infra
#   terraform init
#   terraform plan  -var-file="env/dev.tfvars"
#   terraform apply -var-file="env/dev.tfvars"

subscription_id      = "" # Set to your Azure subscription ID
resource_group_name  = "rg-devvm"
location             = "westus2"
resource_name_suffix = "procgen-dev"

# ── Dev VM (optional overrides) ─────────────────────────────────────
# vnet_address_space    = "10.1.0.0/16"
# devvm_subnet_prefix   = "10.1.1.0/24"
# bastion_subnet_prefix = "10.1.2.0/26"
# vm_size               = "Standard_D4s_v5"
# admin_username        = "devadmin"
# os_disk_size_gb       = 256

# ── Self-Hosted Runner (set deploy_runner=true to enable) ───────────
# deploy_runner  = true
# acr_name       = "acrplatformprocgen"  # Must be globally unique
# runner_image   = "gh-runner:latest"
# github_owner   = "<your-github-owner>"
# github_repo    = "<your-github-repo>"
# runner_name    = "procgen-aci-runner"
# runner_count   = 1
# runner_token   = ""  # Pass via -var instead: terraform apply -var 'runner_token=<token>'
