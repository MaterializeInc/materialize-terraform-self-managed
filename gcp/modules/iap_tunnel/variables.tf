variable "project_id" {
  description = "The ID of the project that holds the VPC network and the load balancers."
  type        = string
  nullable    = false
}

variable "prefix" {
  description = "Prefix to be used for resource names"
  type        = string
  nullable    = false

  validation {
    # The firewall rule is named <prefix>-iap-tunnel-ingress-rule, which has to
    # fit GCP's 63-character limit for resource names.
    condition     = can(regex("^[a-z]([-a-z0-9]{0,37}[a-z0-9])?$", var.prefix))
    error_message = "prefix must be at most 39 lowercase letters, digits and dashes, start with a letter and not end with a dash."
  }
}

variable "dest_group_name" {
  description = "Name of the IAP destination group. Clients pass it to `gcloud compute start-iap-tunnel`. Defaults to `<prefix>-materialize`. IAP allows only 4 to 63 lowercase letters and dashes, so set this if the prefix has digits."
  type        = string
  default     = null

  validation {
    condition     = can(regex("^[a-z][-a-z]{2,61}[a-z]$", coalesce(var.dest_group_name, "${var.prefix}-materialize")))
    error_message = "The destination group name (dest_group_name, or <prefix>-materialize by default) must be 4 to 63 lowercase letters and dashes, starting and ending with a letter. IAP allows no other characters. If prefix has digits, set dest_group_name."
  }
}

variable "region" {
  description = "Region of the load balancers. The destination group is created here, and clients pass it to `gcloud compute start-iap-tunnel`."
  type        = string
  nullable    = false
}

variable "network_name" {
  description = "Name of the VPC network the load balancers are in. Clients pass it to `gcloud compute start-iap-tunnel`, and the firewall rule is created in it."
  type        = string
  nullable    = false
}

variable "balancerd_address" {
  description = "Private address of the balancerd load balancer that clients tunnel to: an IPv4 address, or a DNS name that resolves to one inside the VPC network. Prefer the name balancerd's certificate is issued for."
  type        = string
  nullable    = false

  validation {
    condition     = can(cidrhost("${var.balancerd_address}/32", 0)) || can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)+$", var.balancerd_address))
    error_message = "balancerd_address must be an IPv4 address or a lowercase DNS name."
  }
}

variable "console_address" {
  description = "Private address of the console load balancer, in the same form as balancerd_address. Null leaves the console out of the destination group and the outputs."
  type        = string
  default     = null

  validation {
    condition     = var.console_address == null ? true : (can(cidrhost("${var.console_address}/32", 0)) || can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)+$", var.console_address)))
    error_message = "console_address must be null, an IPv4 address or a lowercase DNS name."
  }
}

variable "members" {
  description = "Principals that may open tunnels, as IAM members: `user:`, `group:`, `serviceAccount:`, `domain:`, or a `principal://` or `principalSet://` federated identity. Each is granted roles/iap.tunnelResourceAccessor on the destination group only."
  type        = list(string)
  nullable    = false

  validation {
    condition = alltrue([
      for member in var.members : can(regex("^(user|group|serviceAccount|domain):[^\\s]+$|^principal(Set)?://[^\\s]+$", member))
    ])
    error_message = "Each member must start with user:, group:, serviceAccount:, domain:, principal:// or principalSet://. allUsers and allAuthenticatedUsers are not accepted."
  }

  validation {
    condition     = length(var.members) == length(distinct(var.members))
    error_message = "members must not contain duplicates."
  }
}

variable "access_condition" {
  description = "IAM condition on every grant in members, for example an access level or a time window. The expression is a CEL expression as IAM conditions take it. Null grants access without a condition."
  type = object({
    title       = string
    expression  = string
    description = optional(string)
  })
  default = null
}

variable "sql_port" {
  description = "Port the balancerd load balancer serves pgwire on."
  type        = number
  default     = 6875
  nullable    = false

  validation {
    condition     = var.sql_port >= 1 && var.sql_port <= 65535 && floor(var.sql_port) == var.sql_port
    error_message = "sql_port must be a port number between 1 and 65535."
  }
}

variable "http_port" {
  description = "Port the balancerd load balancer serves the HTTP API on."
  type        = number
  default     = 6876
  nullable    = false

  validation {
    condition     = var.http_port >= 1 && var.http_port <= 65535 && floor(var.http_port) == var.http_port
    error_message = "http_port must be a port number between 1 and 65535."
  }
}

variable "console_port" {
  description = "Port the console load balancer serves on."
  type        = number
  default     = 8080
  nullable    = false

  validation {
    condition     = var.console_port >= 1 && var.console_port <= 65535 && floor(var.console_port) == var.console_port
    error_message = "console_port must be a port number between 1 and 65535."
  }
}

variable "create_firewall_rule" {
  description = "Whether to create a firewall rule that admits IAP's TCP forwarding range, 35.235.240.0/20, to the ports on the nodes. Set it to false when another rule already admits the range, as the load_balancers module's rules do once the range is in its ingress CIDR blocks."
  type        = bool
  default     = true
  nullable    = false
}

variable "node_service_account_email" {
  description = "The email of the node service account, which the firewall rule targets. Required when create_firewall_rule is true."
  type        = string
  default     = null

  validation {
    condition     = !var.create_firewall_rule || var.node_service_account_email != null
    error_message = "node_service_account_email is required when create_firewall_rule is true."
  }
}
