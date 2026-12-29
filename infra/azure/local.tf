locals {
  name = "${var.prefix}-${var.environment}" # e.g. minij-dev

  # AKS creates Traefik's public IP in its MC_ group with this label; Front Door reaches it by FQDN.
  gateway_dns_label = "${var.prefix}-gw-${var.environment}"
  gateway_fqdn      = "${local.gateway_dns_label}.${var.location}.cloudapp.azure.com"

  tags = {
    CREATED_BY = var.created_by
    purpose    = "minijourney"
  }
}
