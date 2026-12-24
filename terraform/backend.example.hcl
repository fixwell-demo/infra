# Remote state in Cloudflare R2. Copy to backend.hcl (gitignored), fill in the
# placeholders and run `make tf-init`. The access keys are not set here: put
# AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in .env.
bucket    = "<bucket>"
key       = "infra/terraform.tfstate"
region    = "auto"
endpoints = { s3 = "https://<account-id>.r2.cloudflarestorage.com" }

use_lockfile                = true
use_path_style              = true
skip_credentials_validation = true
skip_metadata_api_check     = true
skip_region_validation      = true
skip_requesting_account_id  = true
skip_s3_checksum            = true
