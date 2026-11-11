output "gateway_name" {
  value = "traefik-gateway"
}

output "gateway_namespace" {
  value = kubernetes_namespace_v1.traefik.metadata[0].name
}

output "app_namespace" {
  value = kubernetes_namespace_v1.app.metadata[0].name
}

output "server_service_account" {
  value = kubernetes_service_account_v1.server.metadata[0].name
}

output "frontdoor_endpoint_hostname" {
  value = local.azure.frontdoor_endpoint_hostname
}
