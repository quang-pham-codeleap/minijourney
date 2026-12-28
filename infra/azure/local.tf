locals {
  name = "${var.prefix}-${var.environment}" # e.g. minij-dev

  # AKS creates Traefik's public IP in its MC_ group with this label; Front Door reaches it by FQDN.
  gateway_dns_label = "${var.prefix}-gw-${var.environment}"
  gateway_fqdn      = "${local.gateway_dns_label}.${var.location}.cloudapp.azure.com"

  tags = {
    CREATED_BY = var.created_by
    purpose    = "minijourney"
  }

  # Kubernetes names that Azure resources depend on: the deploy identity's namespace-scoped grant
  # uses them, and so does infra/cluster. This root owns them because it is applied first;
  # infra/cluster reads them from the outputs, so the two roots cannot disagree.
  app_namespace          = "app"
  server_service_account = "server"
}
