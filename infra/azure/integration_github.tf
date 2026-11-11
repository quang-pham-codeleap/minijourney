# What CI gets: GitHub Actions logs in as this identity through OIDC (no stored secret), pushes
# images and deploys the Helm chart into the app namespace only. The CRD permissions Azure RBAC
# cannot express are in infra/cluster/integration_github.tf.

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
    # Lets `az aks get-credentials` fetch a kubeconfig; grants nothing inside the cluster.
    aks_cluster_user = {
      scope = azurerm_kubernetes_cluster.main.id
      role  = "Azure Kubernetes Service Cluster User Role"
    }
    # Namespace-scoped: the deploy identity can only write inside the app namespace.
    aks_rbac_writer_app = {
      scope = "${azurerm_kubernetes_cluster.main.id}/namespaces/${local.app_namespace}"
      role  = "Azure Kubernetes Service RBAC Writer"
    }
    rg_reader = {
      scope = azurerm_resource_group.main.id
      role  = "Reader"
    }
  }
}
