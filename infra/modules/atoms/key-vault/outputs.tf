output "id" {
  description = "Vault id. Becomes available only once the admin grant has propagated, so secrets can use it directly."
  value       = azurerm_key_vault.default.id
  depends_on  = [time_sleep.rbac_propagation]
}

output "name" {
  value = azurerm_key_vault.default.name
}

output "vault_uri" {
  value = azurerm_key_vault.default.vault_uri
}
