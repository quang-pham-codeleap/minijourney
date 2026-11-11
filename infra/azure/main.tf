locals {
  name = "${var.prefix}-${var.environment}" # e.g. minij-dev

  tags = {
    CREATED_BY = var.created_by
    purpose    = "minijourney"
  }
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}
