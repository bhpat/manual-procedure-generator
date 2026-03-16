# Procedure Generation - Open Networking Configuration (Dev)
# This variant deploys all resources with public endpoints (open networking).
# Suitable for development and POC environments.
#
# Usage:
#   cd infra/open
#   terraform init -backend-config="env/dev.backend.hcl"
#   terraform plan  -var-file="env/dev.tfvars"
#   terraform apply -var-file="env/dev.tfvars"

subscription_id          = "" # Set to your open/dev Azure subscription ID

project_name             = "procgen"
environment              = "dev"
location                 = "West US 2"
app_service_sku          = "B1"
storage_replication_type = "LRS"
bot_sku                  = "F0"
ai_services_sku          = "S0"

entra_domain            = ""
create_test_users       = true
test_user_password      = ""
