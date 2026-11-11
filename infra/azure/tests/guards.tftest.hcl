# Variable guardrails, offline: mocked providers, no Azure login, no state.
# Run through infra/scripts/verify.sh.
#
# Only validations are tested. A full mocked plan is not worth it here: the azurerm mock leaves
# computed blocks such as the cluster's kubelet_identity empty, so the plan fails on indexing.

mock_provider "azurerm" {
  # The provider validates these as UUIDs even under a mock.
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-00000000000a"
      subscription_id = "a5f932d9-c773-4a18-bba4-d37f82f974a3"
      object_id       = "00000000-0000-0000-0000-00000000000b"
      client_id       = "00000000-0000-0000-0000-00000000000c"
    }
  }
}
mock_provider "random" {}
mock_provider "time" {}

variables {
  subscription_id   = "a5f932d9-c773-4a18-bba4-d37f82f974a3"
  created_by        = "test"
  github_repository = "owner/repo"
}

# The guardrail: this project may only ever touch the Playground subscription.
run "rejects_other_subscription" {
  command = plan

  variables {
    subscription_id = "00000000-0000-0000-0000-000000000000"
  }

  expect_failures = [var.subscription_id]
}

run "rejects_invalid_prefix" {
  command = plan

  variables {
    prefix = "Minij-Dev"
  }

  expect_failures = [var.prefix]
}
