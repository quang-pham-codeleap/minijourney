variable "subscription_id" {
  description = "Playground subscription. Guardrail: never point this anywhere else."
  type        = string

  validation {
    condition     = var.subscription_id == "a5f932d9-c773-4a18-bba4-d37f82f974a3"
    error_message = "minijourney may only be deployed to the Code Leap Playground subscription."
  }
}

variable "prefix" {
  description = "Short lowercase alphanumeric prefix used in every resource name."
  type        = string
  default     = "minij"

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.prefix))
    error_message = "prefix must be 2-8 lowercase alphanumeric characters."
  }
}

variable "environment" {
  type    = string
  default = "dev"
}

variable "location" {
  type    = string
  default = "westeurope"
}

variable "created_by" {
  description = "Value of the CREATED_BY tag (the human owner)."
  type        = string
}

variable "github_repository" {
  description = "GitHub repo in owner/name form that deploys through OIDC."
  type        = string
}

variable "github_environment" {
  description = "GitHub environment whose jobs may log in as the deploy identity."
  type        = string
  default     = "dev"
}

variable "github_oidc_subject" {
  description = <<-EOT
    Override for the federated credential subject. Leave null for the default
    repo:<owner>/<repo>:environment:<env>. Check the repo's format first:
    gh api repos/<owner>/<repo>/actions/oidc/customization/sub
  EOT
  type        = string
  default     = null
}

variable "kubernetes_version" {
  description = "AKS version. null = Azure's current default."
  type        = string
  default     = null
}

# Playground (westeurope) does not offer B2s and has 0 vCPU quota for the Basv2 and DASv5 families.
# Check before changing:  az vm list-usage -l westeurope  /  az vm list-skus -l westeurope
variable "system_vm_size" {
  description = "2 vCPU / 4 GB, family Dalv6 (NVMe)."
  type        = string
  default     = "Standard_D2als_v6"
}

variable "workload_vm_size" {
  description = "2 vCPU / 8 GB, family Dav6 (NVMe), successor of D2as_v5."
  type        = string
  default     = "Standard_D2as_v6"
}

variable "workload_min_count" {
  type    = number
  default = 1
}

variable "workload_max_count" {
  description = "Keep peak vCPU (system + workload max + 1 surge) at or below 8."
  type        = number
  default     = 2
}

variable "waf_enabled" {
  description = "Attach a Standard-SKU WAF policy with a single rate-limit custom rule."
  type        = bool
  default     = true
}

variable "waf_rate_limit_per_minute" {
  description = "Requests per client IP per minute before Front Door blocks."
  type        = number
  default     = 300
}
