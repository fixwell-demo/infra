output "server_ipv4" {
  description = "Public IPv4 address of the server."
  value       = hcloud_server.this.ipv4_address
}

output "server_name" {
  description = "Name of the server."
  value       = hcloud_server.this.name
}

output "hostnames" {
  description = "Fully qualified names that point at the server."
  value       = sort([for record in cloudflare_dns_record.host : record.name])
}

output "admin_user" {
  description = "Administrator account on the server."
  value       = var.admin_user
}
