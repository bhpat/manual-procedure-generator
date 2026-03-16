###############################################################################
# Developer VM — Windows 11 with Azure Bastion
#
# Always deployed. Includes VNet, Bastion, NAT Gateway, NSG, Key Vault,
# and a TF state storage account for future remote-state migration.
###############################################################################

# ── VNet and Subnets ────────────────────────────────────────────────────────

resource "azurerm_virtual_network" "devvm" {
  name                = "vnet-devvm-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  address_space       = [var.vnet_address_space]

  tags = local.common_tags
}

resource "azurerm_subnet" "devvm" {
  name                 = "snet-devvm"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.devvm.name
  address_prefixes     = [var.devvm_subnet_prefix]
}

resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.devvm.name
  address_prefixes     = [var.bastion_subnet_prefix]
}

# ── NSG — Dev VM subnet ────────────────────────────────────────────────────

resource "azurerm_network_security_group" "devvm" {
  name                = "nsg-devvm-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location

  security_rule {
    name                       = "AllowBastionRDP"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3389"
    source_address_prefix      = var.bastion_subnet_prefix
    destination_address_prefix = var.devvm_subnet_prefix
  }

  security_rule {
    name                       = "DenyAllInbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  tags = local.common_tags
}

resource "azurerm_subnet_network_security_group_association" "devvm" {
  subnet_id                 = azurerm_subnet.devvm.id
  network_security_group_id = azurerm_network_security_group.devvm.id
}

# ── Random password for VM admin ───────────────────────────────────────────

resource "random_password" "vm_admin" {
  length           = 24
  special          = true
  override_special = "!@#$%^&*"
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
}

# ── Key Vault — store VM admin password ────────────────────────────────────

resource "azurerm_key_vault" "devvm" {
  name                      = "kv-devvm-${var.resource_name_suffix}"
  resource_group_name       = azurerm_resource_group.platform.name
  location                  = azurerm_resource_group.platform.location
  tenant_id                 = data.azurerm_client_config.current.tenant_id
  sku_name                  = "standard"
  enable_rbac_authorization = true
  purge_protection_enabled  = false

  tags = local.common_tags
}

resource "azurerm_role_assignment" "kv_deployer" {
  scope                = azurerm_key_vault.devvm.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_secret" "vm_admin_password" {
  name         = "devvm-admin-password"
  value        = random_password.vm_admin.result
  key_vault_id = azurerm_key_vault.devvm.id

  depends_on = [azurerm_role_assignment.kv_deployer]
}

# ── Storage Account — Terraform remote state ──────────────────────────────

resource "azurerm_storage_account" "tfstate" {
  name                     = "stdevvmtfstate${replace(var.resource_name_suffix, "-", "")}"
  resource_group_name      = azurerm_resource_group.platform.name
  location                 = azurerm_resource_group.platform.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"

  shared_access_key_enabled       = true # Required for Terraform azurerm backend
  allow_nested_items_to_be_public = false

  tags = local.common_tags
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "tfstate_deployer" {
  scope                = azurerm_storage_account.tfstate.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = data.azurerm_client_config.current.object_id
}

# ── Azure Bastion ──────────────────────────────────────────────────────────

resource "azurerm_public_ip" "bastion" {
  name                = "pip-bastion-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  allocation_method   = "Static"
  sku                 = "Standard"

  tags = local.common_tags
}

resource "azurerm_bastion_host" "main" {
  name                = "bastion-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  sku                 = "Basic"

  ip_configuration {
    name                 = "bastion-ip-config"
    subnet_id            = azurerm_subnet.bastion.id
    public_ip_address_id = azurerm_public_ip.bastion.id
  }

  tags = local.common_tags
}

# ── NAT Gateway — Outbound internet for Dev VM subnet ─────────────────────

resource "azurerm_public_ip" "nat" {
  name                = "pip-nat-devvm-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  allocation_method   = "Static"
  sku                 = "Standard"

  tags = local.common_tags
}

resource "azurerm_nat_gateway" "devvm" {
  name                    = "nat-devvm-${var.resource_name_suffix}"
  resource_group_name     = azurerm_resource_group.platform.name
  location                = azurerm_resource_group.platform.location
  sku_name                = "Standard"
  idle_timeout_in_minutes = 10

  tags = local.common_tags
}

resource "azurerm_nat_gateway_public_ip_association" "devvm" {
  nat_gateway_id       = azurerm_nat_gateway.devvm.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "devvm" {
  subnet_id      = azurerm_subnet.devvm.id
  nat_gateway_id = azurerm_nat_gateway.devvm.id
}

# ── Windows 11 Developer VM ───────────────────────────────────────────────

resource "azurerm_network_interface" "devvm" {
  name                = "nic-devvm-${var.resource_name_suffix}"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.devvm.id
    private_ip_address_allocation = "Dynamic"
  }

  tags = local.common_tags
}

resource "azurerm_windows_virtual_machine" "devvm" {
  name                = "vm-devvm-${var.resource_name_suffix}"
  computer_name       = "devvm"
  resource_group_name = azurerm_resource_group.platform.name
  location            = azurerm_resource_group.platform.location
  size                = var.vm_size
  admin_username      = var.admin_username
  admin_password      = random_password.vm_admin.result

  network_interface_ids = [azurerm_network_interface.devvm.id]

  os_disk {
    name                 = "osdisk-devvm-${var.resource_name_suffix}"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = "MicrosoftWindowsDesktop"
    offer     = "windows-11"
    sku       = "win11-24h2-ent"
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}
