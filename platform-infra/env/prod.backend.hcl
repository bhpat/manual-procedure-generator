# Terraform backend config — platform-infra/prod environment
# Usage: terraform init -backend-config="env/prod.backend.hcl"
# TODO: Set up remote state storage and populate these values.
resource_group_name  = ""
storage_account_name = ""
container_name       = "tfstate"
key                  = "platform-prod.terraform.tfstate"
use_azuread_auth     = true
