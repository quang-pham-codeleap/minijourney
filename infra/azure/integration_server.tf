# What the server pod gets in Azure: an identity it assumes through its Kubernetes service account
# (infra/cluster/integration_server.tf), read access to the vault, and its secret.

module "server_identity" {
  source = "../modules/atoms/workload-identity"

  name                = "id-${var.prefix}-server-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags

  federated_credential = {
    name    = "aks-${local.app_namespace}-${local.server_service_account}"
    issuer  = azurerm_kubernetes_cluster.main.oidc_issuer_url
    subject = "system:serviceaccount:${local.app_namespace}:${local.server_service_account}"
  }

  role_assignments = {
    # Read by the Key Vault CSI driver on the pod's behalf (deploy/helm/app SecretProviderClass).
    kv_secrets_user = {
      scope = module.key_vault.id
      role  = "Key Vault Secrets User"
    }
  }
}

# Demo secret, mounted into the server pod via the CSI driver.
# NOTE: the value is stored in Terraform state (accepted for this playground).
resource "random_password" "demo_secret" {
  length  = 32
  special = false
}

resource "azurerm_key_vault_secret" "demo" {
  name         = "demo-secret"
  value        = random_password.demo_secret.result
  key_vault_id = module.key_vault.id
}
