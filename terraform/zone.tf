# Zone settings. Each one already exists on the zone, so creating the resource
# changes its value (no import), and removing it here leaves the value in place.

# Full (strict): the origin certificate is checked, not only used. Apply this only
# once the server presents a publicly trusted certificate (Traefik in acme mode):
# with a self-signed one every host answers 526. Until then, set the mode to full.
resource "cloudflare_zone_setting" "ssl" {
  zone_id    = data.cloudflare_zone.this.id
  setting_id = "ssl"
  value      = var.cloudflare_ssl_mode
}

resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = data.cloudflare_zone.this.id
  setting_id = "min_tls_version"
  value      = "1.2"
}

resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = data.cloudflare_zone.this.id
  setting_id = "always_use_https"
  value      = "on"
}

# "on" is TLS 1.3 without 0-RTT ("zrt" would add it), which can be replayed.
resource "cloudflare_zone_setting" "tls_1_3" {
  zone_id    = data.cloudflare_zone.this.id
  setting_id = "tls_1_3"
  value      = "on"
}

resource "cloudflare_zone_setting" "automatic_https_rewrites" {
  zone_id    = data.cloudflare_zone.this.id
  setting_id = "automatic_https_rewrites"
  value      = "on"
}
