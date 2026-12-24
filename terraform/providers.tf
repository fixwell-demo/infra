# Tokens are read from the environment (HCLOUD_TOKEN and CLOUDFLARE_API_TOKEN),
# so none appears in the code or in a variable file.
provider "hcloud" {}

provider "cloudflare" {}
