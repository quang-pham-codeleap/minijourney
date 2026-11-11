resource "azurerm_virtual_network" "main" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  address_space       = ["10.50.0.0/16"]
  tags                = local.tags
}

# No NSG on the subnet: AKS manages the NSG rules for the load balancer itself
# (driven by the azure-allowed-service-tags annotation on the Traefik Service).
resource "azurerm_subnet" "aks" {
  name                 = "snet-aks"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.50.0.0/22"]
}

# Front Door origin. Traefik's LoadBalancer Service adopts this IP (infra/cluster/kubernetes_traefik.tf)
# through the azure-pip-name annotation, so the address survives reinstalls.
resource "azurerm_public_ip" "gateway" {
  name                = "pip-${var.prefix}-gateway-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = "${var.prefix}-gw-${var.environment}"
  tags                = local.tags
}
