terraform {
  backend "azurerm" {
    resource_group_name  = "rg-minij-tfstate"
    storage_account_name = "stminijtfstate"
    container_name       = "tfstate"
    key                  = "cluster.tfstate"
    use_azuread_auth     = true
    subscription_id      = "a5f932d9-c773-4a18-bba4-d37f82f974a3"
  }
}
