# Root 2: the in-cluster platform. Separate from infra/azure because the kubernetes and helm
# providers need a live cluster at plan time. Apply infra/azure first.

terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.13"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.5"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.5"
    }
  }

  # State location from the shared file:  terraform init -backend-config=../backends/dev.json
  backend "azurerm" {
    key              = "cluster.tfstate"
    use_azuread_auth = true
  }
}
