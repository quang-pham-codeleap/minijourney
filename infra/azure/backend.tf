# State lives in the storage account created by infra/bootstrap.sh.
# Shared-key access is disabled on that account, so Entra ID auth is mandatory.
terraform {
  backend "azurerm" {
    resource_group_name  = "rg-minij-tfstate"
    storage_account_name = "stminijtfstate"
    container_name       = "tfstate"
    key                  = "azure.tfstate"
    use_azuread_auth     = true
    subscription_id      = "a5f932d9-c773-4a18-bba4-d37f82f974a3"
  }
}
