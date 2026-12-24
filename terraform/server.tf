data "cloudflare_ip_ranges" "this" {}

locals {
  http_source_cidrs = var.http_allowed_cidrs != null ? var.http_allowed_cidrs : concat(
    data.cloudflare_ip_ranges.this.ipv4_cidrs,
    data.cloudflare_ip_ranges.this.ipv6_cidrs,
  )
}

resource "hcloud_ssh_key" "this" {
  name       = var.server_name
  public_key = var.ssh_public_key
}

# Inbound only: with no outbound rule, Hetzner allows all outbound traffic.
resource "hcloud_firewall" "this" {
  name = var.server_name

  rule {
    description = "SSH"
    direction   = "in"
    protocol    = "tcp"
    port        = "22"
    source_ips  = var.ssh_allowed_cidrs
  }

  rule {
    description = "HTTP"
    direction   = "in"
    protocol    = "tcp"
    port        = "80"
    source_ips  = local.http_source_cidrs
  }

  rule {
    description = "HTTPS"
    direction   = "in"
    protocol    = "tcp"
    port        = "443"
    source_ips  = local.http_source_cidrs
  }

  rule {
    description = "ICMP"
    direction   = "in"
    protocol    = "icmp"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }

  lifecycle {
    # The records point at IPv4, so an empty IPv4 list would cut off the sites.
    precondition {
      condition     = var.http_allowed_cidrs != null ? true : length(data.cloudflare_ip_ranges.this.ipv4_cidrs) > 0
      error_message = "Cloudflare returned no IPv4 ranges; refusing to write HTTP rules from an empty list."
    }
  }
}

resource "hcloud_server" "this" {
  name         = var.server_name
  server_type  = var.server_type
  image        = var.image
  location     = var.location
  ssh_keys     = [hcloud_ssh_key.this.id]
  firewall_ids = [hcloud_firewall.this.id]

  # User data can be read from the server's metadata service: no secrets in it.
  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    admin_user     = var.admin_user
    ssh_public_key = var.ssh_public_key
  })

  delete_protection  = true
  rebuild_protection = true

  labels = {
    project    = "fixwell"
    managed-by = "terraform"
  }

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
  }

  # These only matter at creation; a later change must not replace the server.
  lifecycle {
    ignore_changes = [user_data, ssh_keys, image]
  }
}
