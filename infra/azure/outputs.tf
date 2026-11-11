output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "location" {
  value = azurerm_resource_group.main.location
}

output "aks_name" {
  value = azurerm_kubernetes_cluster.main.name
}

output "aks_id" {
  value = azurerm_kubernetes_cluster.main.id
}

output "acr_name" {
  value = azurerm_container_registry.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "server_identity_client_id" {
  value = azurerm_user_assigned_identity.server.client_id
}

output "github_identity_client_id" {
  value = azurerm_user_assigned_identity.github.client_id
}

# Object id: the Kubernetes RBAC subject (kind: User) for the deploy identity.
output "github_identity_principal_id" {
  value = azurerm_user_assigned_identity.github.principal_id
}

output "github_oidc_subject" {
  value = local.github_oidc_subject
}

output "tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "subscription_id" {
  value = data.azurerm_client_config.current.subscription_id
}

output "frontdoor_endpoint_hostname" {
  value = azurerm_cdn_frontdoor_endpoint.main.host_name
}

# Front Door sends this in X-Azure-FDID; the HTTPRoute only matches on it.
output "frontdoor_id" {
  value = azurerm_cdn_frontdoor_profile.main.resource_guid
}

output "gateway_pip_name" {
  value = azurerm_public_ip.gateway.name
}

output "gateway_pip_fqdn" {
  value = azurerm_public_ip.gateway.fqdn
}

output "gateway_pip_address" {
  value = azurerm_public_ip.gateway.ip_address
}
