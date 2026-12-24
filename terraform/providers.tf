# Tokens are read from the environment (HCLOUD_TOKEN and CLOUDFLARE_API_TOKEN),
# so none appears in the code or in a variable file. tools/compose.yml puts
# CLOUDFLARE_TERRAFORM_TOKEN, when set, in place of CLOUDFLARE_API_TOKEN.
provider "hcloud" {}

provider "cloudflare" {}
