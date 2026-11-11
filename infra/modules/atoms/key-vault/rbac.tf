# Owner on the subscription grants no Key Vault data-plane rights, so whoever runs Terraform gets
# Secrets Officer here to be able to write secrets at all.
resource "azurerm_role_assignment" "admin" {
  scope                = azurerm_key_vault.default.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = var.admin_principal_id
}

# Role assignments take 1-5 minutes to reach the data plane. The `id` output waits on this, so any
# secret written through it waits too and the first apply does not fail with a 403.
resource "time_sleep" "rbac_propagation" {
  create_duration = "90s"
  depends_on      = [azurerm_role_assignment.admin]
}
