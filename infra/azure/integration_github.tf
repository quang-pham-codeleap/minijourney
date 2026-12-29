# What CI gets: GitHub Actions logs in as this identity through OIDC (no stored secret) and only
# builds and pushes images. Deploys run from a laptop (deploy/deploy-local.sh).

locals {
  github_oidc_subject = coalesce(
    var.github_oidc_subject,
    "repo:${var.github_repository}:environment:${var.github_environment}",
  )
}

module "github_identity" {
  source = "../modules/atoms/workload-identity"

  name                = "id-${var.prefix}-github-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags

  federated_credential = {
    name    = "github-${var.github_environment}"
    issuer  = "https://token.actions.githubusercontent.com"
    subject = local.github_oidc_subject
  }

  role_assignments = {
    acr_push = {
      scope = azurerm_container_registry.main.id
      role  = "AcrPush"
    }
    # `az acr login --name` looks the registry up through Azure Resource Manager.
    rg_reader = {
      scope = azurerm_resource_group.main.id
      role  = "Reader"
    }
  }
}
