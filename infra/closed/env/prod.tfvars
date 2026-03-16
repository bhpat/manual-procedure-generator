# Procedure Generation - Closed Networking Configuration (Production)
# All PaaS services are locked behind private endpoints with VNet integration.
# Production environment with higher-tier SKUs and redundant storage.
#
# Usage:
#   cd infra/closed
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

# Entra ID test users (disabled for production)
entra_domain            = ""
create_test_users       = false
test_user_password      = ""

# Networking (defaults are fine for most deployments)
vnet_address_space            = ["10.0.0.0/16"]
subnet_app_services_cidr      = "10.0.1.0/24"
subnet_private_endpoints_cidr = "10.0.2.0/24"
subnet_container_apps_cidr    = "10.0.4.0/23"
subnet_bastion_cidr           = "10.0.6.0/26"
subnet_devvm_cidr             = "10.0.7.0/24"
