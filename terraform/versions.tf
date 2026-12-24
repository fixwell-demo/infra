terraform {
  required_version = "~> 1.17"

  # Partial configuration: bucket, endpoint and keys are supplied at init time.
  # See backend.example.hcl.
  backend "s3" {}

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.30"
    }
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.72"
    }
  }
}
