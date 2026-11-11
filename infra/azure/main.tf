terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.13"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.13"
    }
  }

  # Only what is fixed for this root. The state location (created by infra/bootstrap.sh) comes from
  # the one shared file:  terraform init -backend-config=../backends/dev.json
  # Shared-key access is disabled on that account, so Entra ID auth is mandatory.
  backend "azurerm" {
    key              = "azure.tfstate"
    use_azuread_auth = true
  }
}
