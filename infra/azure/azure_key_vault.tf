# The app's vault. The atom grants you Secrets Officer and waits for it to propagate, so anything
# written through module.key_vault.id is safe on the first apply. Readers are granted per
# consumer in integration_<consumer>.tf.
module "key_vault" {
  source = "../modules/atoms/key-vault"

  name_prefix         = "kv-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  admin_principal_id  = data.azurerm_client_config.current.object_id
  tags                = local.tags
}
