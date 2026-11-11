resource "random_string" "kv_suffix" {
  length  = 4
  upper   = false
  special = false
}

resource "azurerm_key_vault" "main" {
  name                       = "kv-${local.name}-${random_string.kv_suffix.result}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = local.tags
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
  key_vault_id = azurerm_key_vault.main.id

  # The signed-in user needs Secrets Officer before the data-plane write works.
  depends_on = [time_sleep.kv_rbac_propagation]
}

# Role assignments take 1-5 minutes to become effective on the data plane.
resource "time_sleep" "kv_rbac_propagation" {
  create_duration = "90s"
  depends_on      = [azurerm_role_assignment.user_kv_secrets_officer]
}
