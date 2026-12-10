variable "service_name" {
  description = "Name of the Tailscale Service, without the `svc:` prefix. Clients reach the environment at <service_name>.<tailnet_dns_name>."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.service_name))
    error_message = "service_name must be a DNS label: lowercase letters, digits and hyphens."
  }
}

variable "tailnet_dns_name" {
  description = "The tailnet's MagicDNS name, for example tail1234.ts.net."
  type        = string
}

variable "console_origin" {
  description = "URL the service proxies the console to, for example https+insecure://10.0.0.10:8080. `https+insecure` skips verifying the console's certificate, which is from the cluster's self-signed issuer by default."
  type        = string

  validation {
    condition     = can(regex("^(http|https|https\\+insecure)://", var.console_origin))
    error_message = "console_origin must start with http://, https:// or https+insecure://."
  }
}

variable "sql_target" {
  description = "host:port the service forwards pgwire to, for example 10.0.0.11:6875. TLS stays end to end between the client and balancerd. Null to not expose pgwire."
  type        = string
  default     = null
}

variable "sql_port" {
  description = "Port the service exposes pgwire on."
  type        = number
  default     = 6875
}

variable "routes" {
  description = "Optional CIDRs the connectors also advertise as subnet routes, for clients that need the private addresses rather than the service."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.routes : can(cidrhost(r, 0))])
    error_message = "routes must be CIDRs."
  }
}

variable "tags" {
  description = "Tags the connectors join the tailnet with. Each must be defined in the tailnet policy's tagOwners before this module is applied."
  type        = list(string)
  default     = ["tag:materialize-connector"]

  validation {
    condition     = length(var.tags) > 0 && alltrue([for t in var.tags : startswith(t, "tag:")])
    error_message = "tags must be a non-empty list of names starting with \"tag:\"."
  }
}

variable "tag_owners" {
  description = "Owners of var.tags, used in the policy_additions output."
  type        = list(string)
  default     = ["autogroup:admin"]
}

variable "access_sources" {
  description = "Tailnet sources (users, groups, tags) to grant access to the service in the policy_additions output. Empty adds no grant."
  type        = list(string)
  default     = []
}

variable "issuer" {
  description = "OIDC issuer of the connectors' cloud identity. For GCP: https://accounts.google.com."
  type        = string
}

variable "subject" {
  description = "Expected `sub` claim of the connectors' ID tokens. For GCP: the service account's unique ID."
  type        = string
}

variable "custom_claim_rules" {
  description = "Extra claims the ID tokens must match, as claim name to pattern."
  type        = map(string)
  default     = {}
}

variable "check_tailnet_policy" {
  description = "Read the tailnet policy at plan time and fail if it lacks the policy_additions entries for the tags, the service and any routes. Needs policy read access; set false to skip."
  type        = bool
  default     = true
}
