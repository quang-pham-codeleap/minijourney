locals {
  name = "${var.prefix}-${var.environment}" # e.g. minij-dev

  tags = {
    CREATED_BY = var.created_by
    purpose    = "minijourney"
  }

  # Kubernetes names that Azure resources depend on: the server's federated credential subject and
  # the deploy identity's namespace-scoped grant. This root owns them because it is applied first;
  # infra/cluster reads them from the outputs, so the two roots cannot disagree.
  app_namespace          = "app"
  server_service_account = "server"
}
