# Owner on the subscription grants neither Kubernetes nor Key Vault data-plane
# rights, so everything the user and the identities need is granted here.

# --- AKS identities -----------------------------------------------------------
resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                            = azurerm_container_registry.main.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
  skip_service_principal_aad_check = true
}

# Needed to adopt pip-*-gateway-* and to use snet-aks.
resource "azurerm_role_assignment" "aks_network_contributor" {
  scope                            = azurerm_resource_group.main.id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.identity[0].principal_id
  skip_service_principal_aad_check = true
}

# --- Server workload identity -------------------------------------------------
resource "azurerm_role_assignment" "server_kv_secrets_user" {
  scope                            = azurerm_key_vault.main.id
  role_definition_name             = "Key Vault Secrets User"
  principal_id                     = azurerm_user_assigned_identity.server.principal_id
  skip_service_principal_aad_check = true
}

# --- GitHub deploy identity ---------------------------------------------------
resource "azurerm_role_assignment" "github_acr_push" {
  scope                            = azurerm_container_registry.main.id
  role_definition_name             = "AcrPush"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "github_aks_cluster_user" {
  scope                            = azurerm_kubernetes_cluster.main.id
  role_definition_name             = "Azure Kubernetes Service Cluster User Role"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

# Namespace-scoped: the deploy identity can only write inside "app".
# CRDs (HTTPRoute, SecretProviderClass) are granted via Kubernetes RBAC in infra/cluster.
resource "azurerm_role_assignment" "github_aks_rbac_writer_app" {
  scope                            = "${azurerm_kubernetes_cluster.main.id}/namespaces/app"
  role_definition_name             = "Azure Kubernetes Service RBAC Writer"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "github_rg_reader" {
  scope                            = azurerm_resource_group.main.id
  role_definition_name             = "Reader"
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  skip_service_principal_aad_check = true
}

# --- Signed-in user -----------------------------------------------------------
resource "azurerm_role_assignment" "user_aks_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "user_kv_secrets_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}
