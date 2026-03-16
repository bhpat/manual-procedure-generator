###############################################################################
# Azure AI Video Indexer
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
