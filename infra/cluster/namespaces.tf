# The platform owns namespaces, service accounts and RBAC (here).
# The app chart owns workloads, Services and HTTPRoutes (deploy/helm/app).

resource "kubernetes_namespace_v1" "app" {
  metadata {
    name = var.app_namespace
    labels = {
      "app.kubernetes.io/part-of" = "minijourney"
    }
  }
}

# Bound to id-minij-server-dev through the federated credential in infra/azure
# (subject system:serviceaccount:app:server).
resource "kubernetes_service_account_v1" "server" {
  metadata {
    name      = "server"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
    annotations = {
      "azure.workload.identity/client-id" = local.azure.server_identity_client_id
    }
  }
  # The azure.workload.identity/use label belongs on the pod template
  # (deploy/helm/app), not here.
}

# Safety net for pods that forget to set requests (small nodes).
resource "kubernetes_limit_range_v1" "app_defaults" {
  metadata {
    name      = "defaults"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }

  spec {
    limit {
      type = "Container"
      default_request = {
        cpu    = "50m"
        memory = "64Mi"
      }
    }
  }
}
