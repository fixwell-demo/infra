variable "domain" {
  description = "Domain of the Cloudflare zone that holds the records."
  type        = string
  default     = "fixwelldemo.com"
  nullable    = false

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", var.domain))
    error_message = "domain must be a lowercase domain name without a trailing dot."
  }
}

variable "subdomains" {
  description = "Hosts under the domain that point at the server. The apex is always included."
  type        = set(string)
  default     = ["site", "app", "api", "flows", "ai", "chain", "whoami"]
  nullable    = false

  validation {
    condition     = alltrue([for label in var.subdomains : can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", label))])
    error_message = "Each subdomain must be a single lowercase DNS label."
  }
}

variable "server_name" {
  description = "Name of the server in Hetzner Cloud; also used for its SSH key and firewall."
  type        = string
  default     = "fixwell-1"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.server_name))
    error_message = "server_name must be a lowercase host name label."
  }
}

variable "server_type" {
  description = "Hetzner Cloud server type."
  type        = string
  default     = "cx33"
  nullable    = false

  validation {
    condition     = contains(["cx23", "cx33", "cx43"], var.server_type)
    error_message = "server_type must be one of cx23, cx33 or cx43."
  }
}

variable "location" {
  description = "Hetzner Cloud location."
  type        = string
  default     = "nbg1"
  nullable    = false

  validation {
    condition     = contains(["fsn1", "nbg1", "hel1"], var.location)
    error_message = "location must be one of fsn1, nbg1 or hel1."
  }
}

variable "image" {
  description = "Operating system image used when the server is created."
  type        = string
  default     = "ubuntu-24.04"
  nullable    = false

  validation {
    # The first-boot configuration is written for Ubuntu.
    condition     = can(regex("^ubuntu-[0-9]{2}\\.[0-9]{2}$", var.image))
    error_message = "image must be an Ubuntu release such as ubuntu-24.04."
  }
}

variable "ssh_public_key" {
  description = "ed25519 public key installed for the administrator on first boot. Changing it later does not change the server: rotate keys with Ansible."
  type        = string
  nullable    = false

  validation {
    condition     = startswith(var.ssh_public_key, "ssh-ed25519 ")
    error_message = "ssh_public_key must be an ed25519 public key (it starts with \"ssh-ed25519 \")."
  }
}

variable "admin_user" {
  description = "Administrator account created on first boot. Fixed once the server exists: a later change is not applied to it."
  type        = string
  default     = "deploy"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,31}$", var.admin_user)) && var.admin_user != "root"
    error_message = "admin_user must be a valid Linux user name other than root."
  }
}

variable "ssh_allowed_cidrs" {
  description = "Source ranges that may reach SSH."
  type        = list(string)
  default     = ["0.0.0.0/0", "::/0"]
  nullable    = false

  validation {
    condition     = length(var.ssh_allowed_cidrs) > 0 && alltrue([for cidr in var.ssh_allowed_cidrs : try(cidrhost(cidr, 0) == split("/", cidr)[0], false)])
    error_message = "ssh_allowed_cidrs must be a non-empty list of CIDR ranges written as network addresses (203.0.113.0/24, not 203.0.113.5/24)."
  }
}

variable "http_allowed_cidrs" {
  description = "Source ranges that may reach HTTP and HTTPS. Null means Cloudflare's published ranges."
  type        = list(string)
  default     = null

  validation {
    # A conditional, because || does not short-circuit around a null list.
    condition = var.http_allowed_cidrs == null ? true : (
      length(var.http_allowed_cidrs) > 0 && alltrue([for cidr in var.http_allowed_cidrs : try(cidrhost(cidr, 0) == split("/", cidr)[0], false)])
    )
    error_message = "http_allowed_cidrs must be null or a non-empty list of CIDR ranges written as network addresses."
  }
}

variable "blocked_user_agents" {
  description = "Lowercase fragments of scanner user agents. A request whose user agent contains one is blocked."
  type        = list(string)
  default     = ["sqlmap", "nikto", "nuclei", "masscan", "zgrab", "nmap scripting engine", "wpscan", "dirbuster", "gobuster"]
  nullable    = false

  validation {
    # Short or empty fragments would block ordinary visitors.
    condition     = length(var.blocked_user_agents) > 0 && alltrue([for agent in var.blocked_user_agents : can(regex("^[a-z0-9 ._/-]{4,}$", agent))])
    error_message = "blocked_user_agents must be a non-empty list of lowercase fragments of at least 4 characters (letters, digits, space, . _ / -)."
  }
}
