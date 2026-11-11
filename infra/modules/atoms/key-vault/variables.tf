variable "name_prefix" {
  description = "Vault name without the random suffix, e.g. kv-minij-dev. The full name must stay within 24 characters."
  type        = string

  validation {
    condition     = length(var.name_prefix) <= 19
    error_message = "name_prefix must be at most 19 characters (the vault name gets a 5-character suffix, limit 24)."
  }
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "tenant_id" {
  type = string
}

variable "admin_principal_id" {
  description = "Object id granted Key Vault Secrets Officer: the identity that runs Terraform."
  type        = string
}

variable "tags" {
  type = map(string)
}
