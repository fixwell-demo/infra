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
  ssh_public_key     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEONLYNOTAREALKEY000000000000000 operator@example.com"
  admin_user         = "deploy"
  ssh_allowed_cidrs  = ["0.0.0.0/0", "::/0"]
  http_allowed_cidrs = null
}

run "firewall_http_is_cloudflare_only" {
  command = plan

  assert {
    condition     = length([for r in hcloud_firewall.this.rule : r if contains(["80", "443"], coalesce(r.port, "none"))]) == 2
    error_message = "Expected one rule for port 80 and one for port 443."
  }

  assert {
    condition = alltrue([
      for r in hcloud_firewall.this.rule : toset(r.source_ips) == toset(["198.51.100.0/24", "2001:db8::/32"])
      if contains(["80", "443"], coalesce(r.port, "none"))
    ])
    error_message = "Ports 80 and 443 must be open to the Cloudflare ranges and nothing else."
  }

  assert {
    condition = alltrue([
      for r in hcloud_firewall.this.rule : !contains(r.source_ips, "0.0.0.0/0") && !contains(r.source_ips, "::/0")
      if contains(["80", "443"], coalesce(r.port, "none"))
    ])
    error_message = "Ports 80 and 443 must not be open to everyone."
  }
}

run "firewall_allows_only_expected_ports" {
  command = plan

  assert {
    condition     = toset([for r in hcloud_firewall.this.rule : r.port if r.protocol == "tcp"]) == toset(["22", "80", "443"])
    error_message = "The only inbound TCP ports are 22, 80 and 443."
  }

  assert {
    condition     = alltrue([for r in hcloud_firewall.this.rule : r.direction == "in" && contains(["tcp", "icmp"], r.protocol)])
    error_message = "Only inbound TCP and ICMP rules are expected."
  }
}

run "empty_cloudflare_ranges_are_refused" {
  command = plan

  override_data {
    target          = data.cloudflare_ip_ranges.this
    override_during = plan
    values = {
      ipv4_cidrs = []
      ipv6_cidrs = []
    }
  }

  expect_failures = [hcloud_firewall.this]
}

run "http_allowed_cidrs_overrides_cloudflare" {
  command = plan

  variables {
    http_allowed_cidrs = ["203.0.113.0/24"]
  }

  assert {
    condition = alltrue([
      for r in hcloud_firewall.this.rule : toset(r.source_ips) == toset(["203.0.113.0/24"])
      if contains(["80", "443"], coalesce(r.port, "none"))
    ])
    error_message = "http_allowed_cidrs must replace the Cloudflare ranges."
  }
}

run "server_has_protection_and_firewall" {
  command = plan

  assert {
    condition     = hcloud_server.this.delete_protection && hcloud_server.this.rebuild_protection
    error_message = "Delete and rebuild protection must be on."
  }

  assert {
    condition     = hcloud_server.this.firewall_ids == toset([tonumber(hcloud_firewall.this.id)])
    error_message = "The server must have exactly the one firewall."
  }

  assert {
    condition     = length(hcloud_server.this.ssh_keys) == 1 && hcloud_server.this.ssh_keys[0] == hcloud_ssh_key.this.id
    error_message = "The server must be created with the SSH key."
  }
}

run "cloud_init_locks_down_ssh" {
  command = plan

  assert {
    condition     = startswith(hcloud_server.this.user_data, "#cloud-config\n")
    error_message = "User data must be a cloud-config document."
  }

  assert {
    condition = alltrue([
      for line in ["PermitRootLogin no", "PasswordAuthentication no", "KbdInteractiveAuthentication no"] :
      strcontains(yamldecode(hcloud_server.this.user_data).write_files[0].content, line)
    ])
    error_message = "sshd must refuse root and password logins."
  }

  assert {
    condition = (
      yamldecode(hcloud_server.this.user_data).users[0].name == "deploy" &&
      yamldecode(hcloud_server.this.user_data).users[0].lock_passwd &&
      yamldecode(hcloud_server.this.user_data).users[0].ssh_authorized_keys[0] == var.ssh_public_key
    )
    error_message = "The administrator needs the public key and a locked password."
  }

  assert {
    condition = (
      length(regexall("(?m)^[\\s-]*(passwd|password|hashed_passwd|plain_text_passwd)\\s*:", hcloud_server.this.user_data)) == 0 &&
      !strcontains(hcloud_server.this.user_data, "chpasswd")
    )
    error_message = "User data must not set any password."
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    server_type    = "cx53"
    location       = "ash"
    ssh_public_key = "ssh-rsa AAAAB3NzaC1yc2EEXAMPLEONLY operator@example.com"
    subdomains     = ["Bad_Label"]
    # Host bits set: the firewall API accepts network addresses only.
    ssh_allowed_cidrs  = ["198.51.100.7/24"]
    http_allowed_cidrs = ["203.0.113.5/24"]
  }

  expect_failures = [
    var.server_type,
    var.location,
    var.ssh_public_key,
    var.subdomains,
    var.ssh_allowed_cidrs,
    var.http_allowed_cidrs,
  ]
}
