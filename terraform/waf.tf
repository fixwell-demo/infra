# WAF rules of the zone, within the Free plan: five custom rules and one rate
# limiting rule, no regular expressions. WordPress logins are rate limited and not
# challenged: the demo logins are public and the sites' own tests log in.

locals {
  # Compared with the lowercased path. /.well-known/ must stay reachable, so
  # each dot directory is named instead of matching every path that starts "/.".
  secret_path_parts = [
    "/.env",
    "/.git/",
    "/.svn/",
    "/.hg/",
    "/.aws/",
    "/.ssh/",
    "/wp-config.php",
  ]
  secret_path_endings = ["/.git", ".sql", ".sql.gz", ".bak", ".dump", ".swp"]

  secret_paths_expression = join(" or ", concat(
    [for part in local.secret_path_parts : "lower(http.request.uri.path) contains \"${part}\""],
    [for ending in local.secret_path_endings : "ends_with(lower(http.request.uri.path), \"${ending}\")"],
  ))

  scanner_expression = join(" or ", [
    for agent in var.blocked_user_agents : "lower(http.user_agent) contains \"${agent}\""
  ])
}

resource "cloudflare_ruleset" "firewall_custom" {
  zone_id     = data.cloudflare_zone.this.id
  name        = "Custom firewall rules"
  description = "managed by terraform"
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  rules = [
    {
      ref         = "block_secret_paths"
      description = "Block requests for secrets, repository metadata and dumps"
      expression  = local.secret_paths_expression
      action      = "block"
      enabled     = true
    },
    {
      ref         = "block_xmlrpc"
      description = "Block the WordPress XML-RPC endpoint"
      # starts_with: PHP also answers /xmlrpc.php/anything.
      expression = "starts_with(lower(http.request.uri.path), \"/xmlrpc.php\")"
      action     = "block"
      enabled    = true
    },
    {
      ref         = "block_scanners"
      description = "Block the user agents of vulnerability scanners"
      expression  = local.scanner_expression
      action      = "block"
      enabled     = true
    },
  ]
}

# Free plan: only the path may be matched, counting is per address (and per data
# center, which the API requires), and period and timeout are both 10 seconds.
resource "cloudflare_ruleset" "rate_limit" {
  zone_id     = data.cloudflare_zone.this.id
  name        = "Rate limiting rules"
  description = "managed by terraform"
  kind        = "zone"
  phase       = "http_ratelimit"

  rules = [
    {
      ref         = "limit_wordpress_logins"
      description = "Limit repeated requests to the WordPress login endpoints"
      # contains: PHP also answers /wp-login.php/anything.
      expression = "http.request.uri.path contains \"/wp-login.php\" or http.request.uri.path contains \"/xmlrpc.php\""
      action     = "block"
      enabled    = true
      ratelimit = {
        characteristics     = ["cf.colo.id", "ip.src"]
        period              = 10
        requests_per_period = 10
        mitigation_timeout  = 10
      }
    },
  ]
}
