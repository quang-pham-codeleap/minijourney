variable "subscription_id" {
  type    = string
  default = "a5f932d9-c773-4a18-bba4-d37f82f974a3"

  validation {
    condition     = var.subscription_id == "a5f932d9-c773-4a18-bba4-d37f82f974a3"
    error_message = "minijourney may only be deployed to the Code Leap Playground subscription."
  }
}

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

variable "app_namespace" {
  type    = string
  default = "app"
}
