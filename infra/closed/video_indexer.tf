###############################################################################
# Azure AI Video Indexer (CLOSED)
#
# NOTE: Video Indexer does not currently support private endpoints.
# It accesses the VI storage account via its system MSI + RBAC.
# The VI storage account allows trusted Azure services (bypass = AzureServices).
###############################################################################

resource "azurerm_video_indexer_account" "main" {
  name                = "vi-${local.base_name}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location

  storage {
    storage_account_id = azurerm_storage_account.vi.id
  }

  identity {
    type = "SystemAssigned"
  }

  tags = local.common_tags
}
