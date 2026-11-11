# Everything this root knows about Azure comes from infra/azure's outputs, read here and nowhere
# else. Every `local.azure.<name>` in this root is an output in infra/azure/outputs.tf.

locals {
  # The same file `terraform init -backend-config=` reads, so the state location has one copy.
  state_backend = jsondecode(file("${path.module}/../backends/dev.json"))
}

data "terraform_remote_state" "azure" {
  backend = "azurerm"
  config = merge(local.state_backend, {
    key              = "azure.tfstate"
    use_azuread_auth = true
  })
}

locals {
  azure = data.terraform_remote_state.azure.outputs
}
