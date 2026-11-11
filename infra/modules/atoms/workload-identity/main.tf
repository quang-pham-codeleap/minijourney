# One user-assigned managed identity, the federated credential that lets one outside workload log
# in as it (a Kubernetes service account, a GitHub environment), and everything it may do in Azure.

resource "azurerm_user_assigned_identity" "default" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "default" {
  name                      = var.federated_credential.name
  user_assigned_identity_id = azurerm_user_assigned_identity.default.id
  issuer                    = var.federated_credential.issuer
  subject                   = var.federated_credential.subject
  audience                  = ["api://AzureADTokenExchange"]
}
