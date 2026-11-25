# The server pod's own ServiceAccount, with no Azure identity.
resource "kubernetes_service_account_v1" "server" {
  metadata {
    name      = local.azure.server_service_account
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }
}
