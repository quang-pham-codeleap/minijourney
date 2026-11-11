# The server pod's Kubernetes identity. infra/azure/integration_server.tf federates exactly this
# namespace/name with the server's managed identity, so the pod gets Azure tokens without a secret.
resource "kubernetes_service_account_v1" "server" {
  metadata {
    name      = local.azure.server_service_account
    namespace = kubernetes_namespace_v1.app.metadata[0].name
    annotations = {
      "azure.workload.identity/client-id" = local.azure.server_identity_client_id
    }
  }
  # The azure.workload.identity/use label belongs on the pod template
  # (deploy/helm/app), not here.
}
