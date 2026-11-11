# --- Pod identity for the server workload (workload identity) ----------------
resource "azurerm_user_assigned_identity" "server" {
  name                = "id-${var.prefix}-server-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "server" {
  name                      = "aks-app-server"
  user_assigned_identity_id = azurerm_user_assigned_identity.server.id
  issuer                    = azurerm_kubernetes_cluster.main.oidc_issuer_url
  subject                   = "system:serviceaccount:app:server"
  audience                  = ["api://AzureADTokenExchange"]
}

# --- CI deploy identity (GitHub Actions OIDC) --------------------------------
locals {
  github_oidc_subject = coalesce(
    var.github_oidc_subject,
    "repo:${var.github_repository}:environment:${var.github_environment}",
  )
}

resource "azurerm_user_assigned_identity" "github" {
  name                = "id-${var.prefix}-github-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "github" {
  name                      = "github-${var.github_environment}"
  user_assigned_identity_id = azurerm_user_assigned_identity.github.id
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = local.github_oidc_subject
  audience                  = ["api://AzureADTokenExchange"]
}
