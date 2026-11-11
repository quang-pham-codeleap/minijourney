# Name must be globally unique and alphanumeric only.
# Pull is granted to the kubelet in azure_aks.tf, push to CI in integration_github.tf.
resource "azurerm_container_registry" "main" {
  name                = "acr${var.prefix}${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}
