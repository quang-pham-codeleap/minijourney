variable "gateway_api_version" {
  description = "Gateway API standard-channel CRD release. The Traefik chart no longer ships these."
  type        = string
  default     = "v1.6.1"
}

variable "traefik_chart_version" {
  description = "Pinned Traefik Helm chart version (https://traefik.github.io/charts)."
  type        = string
  default     = "42.1.3"
}
