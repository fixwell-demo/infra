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

run "one_proxied_a_record_per_host" {
  command = plan

  assert {
    condition = toset([for r in cloudflare_dns_record.host : r.name]) == toset([
      "fixwelldemo.com",
      "site.fixwelldemo.com",
      "app.fixwelldemo.com",
      "api.fixwelldemo.com",
      "flows.fixwelldemo.com",
      "ai.fixwelldemo.com",
      "chain.fixwelldemo.com",
      "whoami.fixwelldemo.com",
    ]) && length(cloudflare_dns_record.host) == 8
    error_message = "Expected one record for the apex and each default subdomain."
  }

  assert {
    condition     = alltrue([for r in cloudflare_dns_record.host : r.type == "A" && r.proxied && r.ttl == 1])
    error_message = "Every record must be a proxied A record with automatic TTL."
  }

  assert {
    condition     = alltrue([for r in cloudflare_dns_record.host : r.content == "203.0.113.10" && r.zone_id == "00000000000000000000000000000000"])
    error_message = "Every record must point at the server, in the zone found by name."
  }

  assert {
    condition     = data.cloudflare_zone.this.filter.name == "fixwelldemo.com"
    error_message = "The zone must be looked up by the domain name."
  }
}

run "no_aaaa_records" {
  command = plan

  assert {
    condition     = length([for r in cloudflare_dns_record.host : r if r.type == "AAAA"]) == 0
    error_message = "The origin is reached over IPv4 only."
  }
}

run "extra_subdomain_adds_one_record" {
  command = plan

  variables {
    subdomains = ["site", "app", "api", "flows", "ai", "chain", "whoami", "status"]
  }

  assert {
    condition     = length(cloudflare_dns_record.host) == 9 && cloudflare_dns_record.host["status"].name == "status.fixwelldemo.com"
    error_message = "One more subdomain must add exactly one record."
  }
}
