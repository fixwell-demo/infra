# Example values only. Copy what you need to a gitignored *.tfvars file or set
# TF_VAR_<name> in .env; variables left out keep their defaults.
domain      = "example.com"
subdomains  = ["site", "app"]
server_name = "example-1"
server_type = "cx23"
location    = "fsn1"
image       = "ubuntu-24.04"
admin_user  = "operator"

ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEONLYNOTAREALKEY000000000000000 operator@example.com"

# Narrowing this locks out every other address.
ssh_allowed_cidrs = ["203.0.113.0/24"]

# null uses Cloudflare's published ranges. A list replaces them, for example
# ["203.0.113.0/24"].
http_allowed_cidrs = null
