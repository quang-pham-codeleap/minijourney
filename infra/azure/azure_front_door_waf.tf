# Optional WAF (var.waf_enabled). The Standard SKU supports custom rules only, so this is a single
# per-client-IP rate limit.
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

    # Matches every request: no client is in 255.255.255.255/32, so the negated match is always
    # true. (A ".*" regex is rejected because it matches the empty string.) The rate limit is
    # evaluated per client IP.
    match_condition {
      match_variable     = "RemoteAddr"
      operator           = "IPMatch"
      negation_condition = true
      match_values       = ["255.255.255.255/32"]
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
