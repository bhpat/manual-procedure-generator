# Procedure Generation - Open Networking Configuration (Production)
# This variant deploys all resources with public endpoints (open networking).
# Production environment with higher-tier SKUs and redundant storage.
#
# Usage:
#   cd infra/open
#   terraform init -backend-config="env/prod.backend.hcl"
#   terraform plan  -var-file="env/prod.tfvars"
#   terraform apply -var-file="env/prod.tfvars"

subscription_id          = "" # Set to your production Azure subscription ID

project_name             = "procgen"
environment              = "prod"
location                 = "West US 2"
app_service_sku          = "P1v3"
storage_replication_type = "GRS"
bot_sku                  = "S1"
ai_services_sku          = "S0"

entra_domain            = ""
create_test_users       = false
test_user_password      = ""
