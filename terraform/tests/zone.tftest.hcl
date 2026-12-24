# Providers are mocked: no credentials, and nothing reaches Hetzner or Cloudflare.
mock_provider "hcloud" {
  override_during = plan

  mock_resource "hcloud_ssh_key" {
    defaults = { id = "101" }
  }

  mock_resource "hcloud_firewall" {
    defaults = { id = "202" }
  }

  mock_resource "hcloud_server" {
    defaults = { ipv4_address = "203.0.113.10" }
  }
}

mock_provider "cloudflare" {
  override_during = plan

  mock_data "cloudflare_ip_ranges" {
    defaults = {
      ipv4_cidrs = ["198.51.100.0/24"]
      ipv6_cidrs = ["2001:db8::/32"]
    }
  }

  mock_data "cloudflare_zone" {
    defaults = { id = "00000000000000000000000000000000" }
  }
}

variables {
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEONLYNOTAREALKEY000000000000000 operator@example.com"
  domain         = "fixwelldemo.com"
}

run "tls_settings_are_pinned" {
  command = plan

  assert {
    condition     = cloudflare_zone_setting.ssl.setting_id == "ssl" && cloudflare_zone_setting.ssl.value == "strict"
    error_message = "SSL mode must be strict."
  }

  assert {
    condition     = cloudflare_zone_setting.min_tls_version.setting_id == "min_tls_version" && cloudflare_zone_setting.min_tls_version.value == "1.2"
    error_message = "The minimum TLS version must be 1.2."
  }

  assert {
    condition     = cloudflare_zone_setting.always_use_https.setting_id == "always_use_https" && cloudflare_zone_setting.always_use_https.value == "on"
    error_message = "Always Use HTTPS must be on."
  }

  assert {
    condition = (
      cloudflare_zone_setting.tls_1_3.value == "on" &&
      cloudflare_zone_setting.automatic_https_rewrites.value == "on"
    )
    error_message = "TLS 1.3 (without 0-RTT) and Automatic HTTPS Rewrites must be on."
  }

  assert {
    condition = alltrue([
      for s in [
        cloudflare_zone_setting.ssl,
        cloudflare_zone_setting.min_tls_version,
        cloudflare_zone_setting.always_use_https,
        cloudflare_zone_setting.tls_1_3,
        cloudflare_zone_setting.automatic_https_rewrites,
      ] : s.zone_id == "00000000000000000000000000000000"
    ])
    error_message = "Every setting belongs to the zone found by name."
  }
}

run "custom_rules_fit_the_plan" {
  command = plan

  assert {
    condition = (
      cloudflare_ruleset.firewall_custom.phase == "http_request_firewall_custom" &&
      cloudflare_ruleset.firewall_custom.kind == "zone" &&
      cloudflare_ruleset.firewall_custom.zone_id == "00000000000000000000000000000000"
    )
    error_message = "The custom rules must be the zone's ruleset of the custom firewall phase."
  }

  assert {
    condition     = length(cloudflare_ruleset.firewall_custom.rules) <= 5
    error_message = "The Free plan allows five custom rules."
  }

  assert {
    condition     = alltrue([for r in cloudflare_ruleset.firewall_custom.rules : length(trimspace(r.description)) > 0])
    error_message = "Every rule needs a description."
  }

  assert {
    condition     = alltrue([for r in cloudflare_ruleset.firewall_custom.rules : contains(["block", "managed_challenge"], r.action) && r.enabled])
    error_message = "Rules are enabled and only block or challenge."
  }

  # A rule that matches everything would take every site down.
  assert {
    condition = alltrue([
      for r in cloudflare_ruleset.firewall_custom.rules :
      strcontains(r.expression, "http.") &&
      !can(regex("(^|[ (])(true|not)($|[ )])", r.expression)) &&
      !can(regex("\"/?\"", r.expression))
    ])
    error_message = "No expression may be true, negated, or compare against \"\" or \"/\"."
  }
}

run "secret_paths_are_blocked_and_well_known_is_not" {
  command = plan

  assert {
    condition = alltrue([
      for path in ["/.env", "/.git/", "/.aws/", "/wp-config.php", ".sql", ".bak"] :
      strcontains(one([for r in cloudflare_ruleset.firewall_custom.rules : r.expression if r.ref == "block_secret_paths"]), "\"${path}\"")
    ])
    error_message = "The secrets rule must name each pinned path."
  }

  # Every quoted value is a fragment, prefix or ending of a path. None may occur
  # in a /.well-known/ address, which rules out "/." and anything as wide.
  assert {
    condition = alltrue([
      for match in regexall("\"([^\"]*)\"", one([for r in cloudflare_ruleset.firewall_custom.rules : r.expression if r.ref == "block_secret_paths"])) :
      !strcontains("/.well-known/security.txt", match[0]) &&
      !strcontains("/.well-known/acme-challenge/token", match[0])
    ])
    error_message = "The secrets rule must not match /.well-known/."
  }
}

run "scanners_are_blocked_and_test_clients_are_not" {
  command = plan

  assert {
    condition = alltrue([
      for agent in ["sqlmap", "nikto", "nuclei", "masscan", "zgrab"] :
      strcontains(one([for r in cloudflare_ruleset.firewall_custom.rules : r.expression if r.ref == "block_scanners"]), "lower(http.user_agent) contains \"${agent}\"")
    ])
    error_message = "The scanner rule must match each scanner, ignoring case."
  }

  assert {
    condition = alltrue([
      for agent in var.blocked_user_agents : alltrue([
        for client in [
          "curl/8.7.1",
          "mozilla/5.0 (x11; linux x86_64) applewebkit/537.36 (khtml, like gecko) headlesschrome/140.0.0.0 safari/537.36",
          "mozilla/5.0 (x11; ubuntu; linux x86_64; rv:140.0) gecko/20100101 firefox/140.0",
          "node",
          "python-requests/2.32.0",
          "go-http-client/2.0",
          "wordpress/6.9; https://site.fixwelldemo.com",
        ] : !strcontains(client, agent)
      ])
    ])
    error_message = "curl, headless browsers and HTTP libraries must not be blocked."
  }
}

run "logins_are_not_challenged" {
  command = plan

  assert {
    condition     = alltrue([for r in cloudflare_ruleset.firewall_custom.rules : r.action == "block"])
    error_message = "Custom rules only block: a challenge would stop the sites' own login tests."
  }

  assert {
    condition     = alltrue([for r in cloudflare_ruleset.firewall_custom.rules : !strcontains(r.expression, "wp-login")])
    error_message = "The login page is rate limited, not blocked or challenged."
  }
}

run "rate_limit_covers_the_login_endpoints" {
  command = plan

  assert {
    condition = (
      cloudflare_ruleset.rate_limit.phase == "http_ratelimit" &&
      cloudflare_ruleset.rate_limit.zone_id == "00000000000000000000000000000000" &&
      length(cloudflare_ruleset.rate_limit.rules) == 1
    )
    error_message = "The Free plan allows one rate limiting rule."
  }

  assert {
    condition = (
      cloudflare_ruleset.rate_limit.rules[0].expression == "http.request.uri.path contains \"/wp-login.php\" or http.request.uri.path contains \"/xmlrpc.php\"" &&
      cloudflare_ruleset.rate_limit.rules[0].action == "block" &&
      length(trimspace(cloudflare_ruleset.rate_limit.rules[0].description)) > 0
    )
    error_message = "The rule must block, and name the two login paths only."
  }

  # cf.colo.id is required by the API; ip.src is what counts each visitor.
  assert {
    condition     = toset(cloudflare_ruleset.rate_limit.rules[0].ratelimit.characteristics) == toset(["cf.colo.id", "ip.src"])
    error_message = "Requests must be counted per IP address."
  }

  assert {
    condition = (
      cloudflare_ruleset.rate_limit.rules[0].ratelimit.period == 10 &&
      cloudflare_ruleset.rate_limit.rules[0].ratelimit.mitigation_timeout == 10
    )
    error_message = "The Free plan allows a 10 second period and timeout only."
  }
}

run "rejects_a_short_user_agent_fragment" {
  command = plan

  variables {
    blocked_user_agents = ["moz"]
  }

  expect_failures = [var.blocked_user_agents]
}

run "rejects_a_user_agent_that_would_match_visitors" {
  command = plan

  variables {
    blocked_user_agents = ["sqlmap", "mozilla"]
  }

  expect_failures = [var.blocked_user_agents]
}

run "rejects_a_user_agent_that_would_match_the_sites_own_clients" {
  command = plan

  variables {
    blocked_user_agents = ["curl"]
  }

  expect_failures = [var.blocked_user_agents]
}

run "xmlrpc_is_blocked_with_any_suffix" {
  command = plan

  assert {
    condition = one([
      for r in cloudflare_ruleset.firewall_custom.rules : r.expression if r.ref == "block_xmlrpc"
    ]) == "starts_with(lower(http.request.uri.path), \"/xmlrpc.php\")"
    error_message = "The XML-RPC rule must match the path and anything after it."
  }
}

run "unencrypted_modes_are_refused" {
  command = plan

  variables {
    cloudflare_ssl_mode = "flexible"
  }

  expect_failures = [var.cloudflare_ssl_mode]
}

run "full_mode_can_be_chosen_for_a_self_signed_origin" {
  command = plan

  variables {
    cloudflare_ssl_mode = "full"
  }

  assert {
    condition     = cloudflare_zone_setting.ssl.value == "full"
    error_message = "The chosen mode must be used."
  }
}
