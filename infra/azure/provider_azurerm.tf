# Auth comes from the Azure CLI login (az login). variables.tf only accepts the Playground subscription.
provider "azurerm" {
  subscription_id     = var.subscription_id
  storage_use_azuread = true

  features {
    key_vault {
      # Soft-deleted vaults stay recoverable; never purge automatically.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

# Whoever runs Terraform: the tenant for the vault, and the principal that gets admin grants.
data "azurerm_client_config" "current" {}
