# Grouped by who reads them. A value read by several consumers sits under the first.

# --- Read by infra/cluster (terraform_remote_state) ---------------------------

output "subscription_id" {
  value = data.azurerm_client_config.current.subscription_id
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "aks_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "app_namespace" {
  value = local.app_namespace
}

output "server_service_account" {
  value = local.server_service_account
}

output "server_identity_client_id" {
  value = module.server_identity.client_id
}

# Object id: the Kubernetes RBAC subject (kind: User) for the deploy identity. Also used by smoke.sh.
output "github_identity_principal_id" {
  value = module.github_identity.principal_id
}

output "gateway_pip_name" {
  value = azurerm_public_ip.gateway.name
}

# --- Read by the deploy: GitHub env vars (scripts/set-github-vars.sh), deploy/deploy-local.sh

output "tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "github_identity_client_id" {
  value = module.github_identity.client_id
}

output "github_oidc_subject" {
  value = local.github_oidc_subject
}

output "acr_name" {
  value = azurerm_container_registry.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "key_vault_name" {
  value = module.key_vault.name
}

# Front Door sends this in X-Azure-FDID; the HTTPRoute only matches on it.
output "frontdoor_id" {
  value = azurerm_cdn_frontdoor_profile.main.resource_guid
}

output "frontdoor_endpoint_hostname" {
  value = azurerm_cdn_frontdoor_endpoint.main.host_name
}

# --- For people and scripts/smoke.sh ------------------------------------------

output "location" {
  value = azurerm_resource_group.main.location
}

output "aks_id" {
  value = azurerm_kubernetes_cluster.main.id
}

output "gateway_pip_fqdn" {
  value = azurerm_public_ip.gateway.fqdn
}

output "gateway_pip_address" {
  value = azurerm_public_ip.gateway.ip_address
}
