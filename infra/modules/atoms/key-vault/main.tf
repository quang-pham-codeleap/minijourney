# The app's Key Vault. RBAC mode only: nobody can read a secret without a role assignment, and
# readers are granted by the caller next to the identity they belong to.

# Soft-deleted vaults keep their name for the retention period; the suffix avoids that clash.
resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}

resource "azurerm_key_vault" "default" {
  name                       = "${var.name_prefix}-${random_string.suffix.result}"
  location                   = var.location
  resource_group_name        = var.resource_group_name
  tenant_id                  = var.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = var.tags
}
