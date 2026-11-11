variable "name" {
  description = "Name of the managed identity, e.g. id-minij-server-dev."
  type        = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "tags" {
  type = map(string)
}

variable "federated_credential" {
  description = <<-EOT
    Who may log in as this identity.
      name     Name of the credential on the identity.
      issuer   OIDC issuer: the AKS cluster's issuer URL, or https://token.actions.githubusercontent.com.
      subject  Exact subject claim, e.g. system:serviceaccount:<namespace>:<sa> or
               repo:<owner>/<repo>:environment:<env>.
  EOT
  type = object({
    name    = string
    issuer  = string
    subject = string
  })
}

variable "role_assignments" {
  description = "Azure role grants for this identity, keyed by a short static label: { label = { scope, role } }."
  type = map(object({
    scope = string
    role  = string
  }))
  default = {}
}
