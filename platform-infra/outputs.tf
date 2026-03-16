###############################################################################
# Outputs — Platform Infrastructure
###############################################################################

# ── Dev VM ──────────────────────────────────────────────────────────────────

output "resource_group_name" {
  value = azurerm_resource_group.platform.name
}

output "vnet_name" {
  value = azurerm_virtual_network.devvm.name
}

output "vnet_id" {
  value = azurerm_virtual_network.devvm.id
}

output "vm_name" {
  value = azurerm_windows_virtual_machine.devvm.name
}

output "vm_principal_id" {
  description = "System-assigned MSI principal ID — use with peer_vnets.sh for RBAC"
  value       = azurerm_windows_virtual_machine.devvm.identity[0].principal_id
}

output "vm_admin_username" {
  value = var.admin_username
}

output "vm_admin_password" {
  value     = random_password.vm_admin.result
  sensitive = true
}

output "key_vault_name" {
  value = azurerm_key_vault.devvm.name
}

output "key_vault_id" {
  value = azurerm_key_vault.devvm.id
}

output "tfstate_storage_account_name" {
  value = azurerm_storage_account.tfstate.name
}

output "tfstate_container_name" {
  value = azurerm_storage_container.tfstate.name
}

# ── Runner (conditional) ───────────────────────────────────────────────────

output "acr_login_server" {
  description = "ACR login server"
  value       = azurerm_container_registry.platform.login_server
}

output "acr_name" {
  description = "ACR name"
  value       = azurerm_container_registry.platform.name
}

output "runner_identity_id" {
  description = "Managed identity ID for the runner (empty if runner not deployed)"
  value       = var.deploy_runner ? azurerm_user_assigned_identity.runner[0].id : ""
}

output "runner_container_group_names" {
  description = "Names of the runner container groups (empty if runner not deployed)"
  value       = var.deploy_runner ? [for cg in azurerm_container_group.runner : cg.name] : []
}
