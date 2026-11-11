# Every grant this identity holds, so a caller's file lists the identity and its rights together.
resource "azurerm_role_assignment" "default" {
  for_each = var.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.default.principal_id

  # The identity was just created; the Entra lookup would fail until it has replicated.
  skip_service_principal_aad_check = true
}
