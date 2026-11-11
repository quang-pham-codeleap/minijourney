resource "azurerm_cdn_frontdoor_profile" "main" {
  name                = "afd-${local.name}"
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = "Standard_AzureFrontDoor" # policy: Premium is denied in Playground
  tags                = local.tags
}

resource "azurerm_cdn_frontdoor_endpoint" "main" {
  name                     = local.name # -> <name>-<hash>.<zone>.azurefd.net
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id
  tags                     = local.tags
}

# Single origin, so no health probe: Azure recommends disabling it in that case,
# and probes would not carry the header the HTTPRoute matches on anyway.
resource "azurerm_cdn_frontdoor_origin_group" "gateway" {
  name                     = "og-gateway"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id
  session_affinity_enabled = false

  load_balancing {}
}

resource "azurerm_cdn_frontdoor_origin" "gateway" {
  name                          = "gateway"
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.gateway.id
  enabled                       = true

  host_name                      = azurerm_public_ip.gateway.fqdn
  origin_host_header             = azurerm_public_ip.gateway.fqdn
  http_port                      = 80
  https_port                     = 443
  certificate_name_check_enabled = true
  priority                       = 1
  weight                         = 1000
}

resource "azurerm_cdn_frontdoor_route" "default" {
  name                          = "default"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.main.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.gateway.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.gateway.id]

  patterns_to_match      = ["/*"]
  supported_protocols    = ["Http", "Https"]
  https_redirect_enabled = true
  forwarding_protocol    = "HttpOnly" # TLS ends at Front Door (see PLAN section 10)
  link_to_default_domain = true
  # No cache block: caching disabled.
}

# --- Optional WAF: Standard SKU supports custom rules only --------------------
resource "azurerm_cdn_frontdoor_firewall_policy" "main" {
  count = var.waf_enabled ? 1 : 0

  name                = "waf${var.prefix}${var.environment}" # alphanumeric only
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = azurerm_cdn_frontdoor_profile.main.sku_name
  enabled             = true
  mode                = "Prevention"
  tags                = local.tags

  custom_rule {
    name                           = "RateLimitPerIp"
    enabled                        = true
    priority                       = 100
    type                           = "RateLimitRule"
    rate_limit_duration_in_minutes = 1
    rate_limit_threshold           = var.waf_rate_limit_per_minute
    action                         = "Block"

    # Matches every request; the rate limit is evaluated per client IP.
    match_condition {
      match_variable     = "RequestUri"
      operator           = "RegEx"
      negation_condition = false
      match_values       = [".*"]
    }
  }
}

resource "azurerm_cdn_frontdoor_security_policy" "main" {
  count = var.waf_enabled ? 1 : 0

  name                     = "waf-default"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id

  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.main[0].id

      association {
        patterns_to_match = ["/*"]

        domain {
          cdn_frontdoor_domain_id = azurerm_cdn_frontdoor_endpoint.main.id
        }
      }
    }
  }
}
