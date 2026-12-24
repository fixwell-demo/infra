data "cloudflare_zone" "this" {
  filter = {
    name = var.domain
  }
}

locals {
  # Fully qualified, because that is what the API stores and returns.
  record_names = merge(
    { "@" = var.domain },
    { for label in var.subdomains : label => "${label}.${var.domain}" },
  )
}

# IPv4 only: Cloudflare serves visitors over IPv6 at its edge.
resource "cloudflare_dns_record" "host" {
  for_each = local.record_names

  zone_id = data.cloudflare_zone.this.id
  name    = each.value
  type    = "A"
  content = hcloud_server.this.ipv4_address
  proxied = true
  ttl     = 1 # automatic
  comment = "managed by terraform"
}
