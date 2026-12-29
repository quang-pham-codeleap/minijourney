# Auth comes from the Azure CLI login (az login). variables.tf only accepts the Playground subscription.
provider "azurerm" {
  subscription_id = var.subscription_id

  # Front Door needs it, and azurerm 5.x registers no providers by default.
  resource_providers_to_register = ["Microsoft.Cdn"]

  features {
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

# Whoever runs Terraform: the tenant, and the principal that gets admin grants.
data "azurerm_client_config" "current" {}
