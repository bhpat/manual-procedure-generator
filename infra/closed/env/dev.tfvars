# Procedure Generation - Closed Networking Configuration (Dev)
# All PaaS services are locked behind private endpoints with VNet integration.
# Suitable for secure development environments.
#
# Usage:
#   cd infra/closed
#   terraform init -backend-config="env/dev.backend.hcl"
#   terraform plan  -var-file="env/dev.tfvars"
#   terraform apply -var-file="env/dev.tfvars"

subscription_id          = "" # Set to your closed/dev Azure subscription ID

project_name             = "procgen"
environment              = "dev"
location                 = "West US 2"
app_service_sku          = "B1"
storage_replication_type = "LRS"
bot_sku                  = "F0"
ai_services_sku          = "S0"

# Entra ID test users (optional — set create_test_users=true and provide domain/password)
entra_domain            = ""
create_test_users       = true
test_user_password      = ""

# Networking (defaults are fine for most deployments)
vnet_address_space            = ["10.0.0.0/16"]
subnet_app_services_cidr      = "10.0.1.0/24"
subnet_private_endpoints_cidr = "10.0.2.0/24"
subnet_container_apps_cidr    = "10.0.4.0/23"
subnet_bastion_cidr           = "10.0.6.0/26"
subnet_devvm_cidr             = "10.0.7.0/24"
