# Only used to look up the cluster's API endpoint (provider_kubernetes.tf). The subscription comes
# from infra/azure, which validates that it is the Playground.
provider "azurerm" {
  subscription_id = local.azure.subscription_id
  features {}
}
