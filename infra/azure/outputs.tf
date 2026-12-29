# Grouped by who reads them. A value read by several consumers sits under the first.

# --- Read by deploy/deploy-local.sh and smoke.sh ------------------------------

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "aks_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "acr_name" {
  value = azurerm_container_registry.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "gateway_dns_label" {
  value = local.gateway_dns_label
}

output "gateway_fqdn" {
  value = local.gateway_fqdn
}

# Front Door sends this in X-Azure-FDID; the HTTPRoute only matches on it.
output "frontdoor_id" {
  value = azurerm_cdn_frontdoor_profile.main.resource_guid
}

output "frontdoor_endpoint_hostname" {
  value = azurerm_cdn_frontdoor_endpoint.main.host_name
}

# Object id of the GitHub identity. smoke.sh uses it to check which roles the identity holds.
output "github_identity_principal_id" {
  value = module.github_identity.principal_id
}

# --- Read by set-github-vars.sh (GitHub variables for the image build) --------

output "subscription_id" {
  value = data.azurerm_client_config.current.subscription_id
}

output "tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "github_identity_client_id" {
  value = module.github_identity.client_id
}

output "github_oidc_subject" {
  value = local.github_oidc_subject
}

# --- For people ---------------------------------------------------------------

output "location" {
  value = azurerm_resource_group.main.location
}

output "aks_id" {
  value = azurerm_kubernetes_cluster.main.id
}
