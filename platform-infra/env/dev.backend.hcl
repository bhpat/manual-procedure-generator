# Terraform backend config — platform-infra/dev environment
# Usage: terraform init -backend-config="env/dev.backend.hcl"
# TODO: Set up remote state storage and populate these values.
resource_group_name  = ""
storage_account_name = ""
container_name       = "tfstate"
key                  = "platform-dev.terraform.tfstate"
use_azuread_auth     = true
