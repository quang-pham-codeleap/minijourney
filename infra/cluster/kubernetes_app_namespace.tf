# The platform owns namespaces, service accounts and RBAC (this root).
# The app chart owns workloads, Services and HTTPRoutes (deploy/helm/app).

# Named by infra/azure, whose deploy grant is scoped to this namespace.
resource "kubernetes_namespace_v1" "app" {
  metadata {
    name = local.azure.app_namespace
    labels = {
      "app.kubernetes.io/part-of" = "minijourney"
    }
  }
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
