data "azurerm_kubernetes_cluster" "main" {
  name                = local.azure.aks_name
  resource_group_name = local.azure.resource_group
}

# Shared with provider_helm.tf.
locals {
  kube_host = data.azurerm_kubernetes_cluster.main.kube_config[0].host
  kube_ca   = base64decode(data.azurerm_kubernetes_cluster.main.kube_config[0].cluster_ca_certificate)

  # Local accounts are disabled, so auth goes through Entra ID via kubelogin,
  # reusing the Code Leap Azure CLI login. The server id is the well-known
  # AKS AAD server application id (same for every AKS cluster).
  kubelogin_args = ["get-token", "--login", "azurecli", "--server-id", "6dae42f8-4368-4678-94ff-3960e28e3630"]
  kubelogin_env  = { AZURE_CONFIG_DIR = pathexpand("~/.azure-codeleap") }
}

provider "kubernetes" {
  host                   = local.kube_host
  cluster_ca_certificate = local.kube_ca

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "kubelogin"
    args        = local.kubelogin_args
    env         = local.kubelogin_env
  }
}
