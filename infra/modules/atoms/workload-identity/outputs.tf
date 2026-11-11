output "id" {
  value = azurerm_user_assigned_identity.default.id
}

output "client_id" {
  description = "What the workload logs in with (azure/login client-id, the service account annotation)."
  value       = azurerm_user_assigned_identity.default.client_id
}

output "principal_id" {
  description = "Object id: the subject of role assignments, and the Kubernetes RBAC user name."
  value       = azurerm_user_assigned_identity.default.principal_id
}
