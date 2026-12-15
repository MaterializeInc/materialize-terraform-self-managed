variable "namespace" {
  description = "Namespace the Tailscale operator and its proxies run in. With install_operator false, the namespace the existing operator runs in."
  type        = string
  nullable    = false
  default     = "tailscale"
}

variable "create_namespace" {
  description = "Whether to create var.namespace. Ignored when install_operator is false. The proxies run privileged, so the module labels a namespace it creates with the `privileged` Pod Security level."
  type        = bool
  nullable    = false
  default     = true
}

variable "chart_version" {
  description = "Version of the tailscale-operator Helm chart. The module needs 1.106 or later."
  type        = string
  nullable    = false
  default     = "1.106.4"
}

variable "install_timeout" {
  description = "Timeout for installing the tailscale-operator Helm chart, in seconds."
  type        = number
  nullable    = false
  default     = 300
}

variable "install_operator" {
  description = "Whether to install the operator. The operator is one per cluster, so for a second Materialize instance in the same cluster, call the module again with this false and a different name_prefix, and make that call depend on the one that installs the operator."
  type        = bool
  nullable    = false
  default     = true
}

variable "oauth_client_id" {
  description = "Client ID the operator authenticates to Tailscale with: a federated identity's (with oauth_audience) or an OAuth client's (with oauth_client_secret). It needs write access to the Services, Devices Core and Auth Keys scopes, and var.operator_tag. Required when install_operator is true."
  type        = string
  default     = null

  validation {
    condition     = !var.install_operator || var.oauth_client_id != null
    error_message = "oauth_client_id is required when install_operator is true."
  }
}

variable "oauth_audience" {
  description = "Audience of the federated identity, for workload identity federation. The operator then authenticates with its Kubernetes service account token and no secret is stored. Set this or oauth_client_secret, not both."
  type        = string
  default     = null
}

variable "oauth_client_secret" {
  description = "Secret of the OAuth client. The chart stores it in a Kubernetes Secret, and it is in the Terraform state. Prefer oauth_audience. Set this or oauth_audience, not both."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = !var.install_operator || ((var.oauth_client_secret == null) != (var.oauth_audience == null))
    error_message = "Set exactly one of oauth_audience and oauth_client_secret when install_operator is true."
  }
}

variable "operator_hostname" {
  description = "Tailnet hostname of the operator's own device."
  type        = string
  nullable    = false
  default     = "tailscale-operator"
}

variable "operator_tag" {
  description = "Tag of the operator's device. It must be the tag on the operator's credentials, and it must own var.proxy_tags in the tailnet policy."
  type        = string
  nullable    = false
  default     = "tag:k8s-operator"

  validation {
    condition     = startswith(var.operator_tag, "tag:")
    error_message = "operator_tag must start with \"tag:\"."
  }
}

variable "proxy_tags" {
  description = "Tags of the proxies, the connectors and the Tailscale Services the operator creates. Tags can't be changed on devices that already exist."
  type        = list(string)
  nullable    = false
  default     = ["tag:k8s"]

  validation {
    condition     = length(var.proxy_tags) > 0 && alltrue([for t in var.proxy_tags : startswith(t, "tag:")])
    error_message = "proxy_tags must be a non-empty list of names starting with \"tag:\"."
  }
}

variable "name_prefix" {
  description = "Prefix for the names of the ProxyClass, ProxyGroup, Connector and Kubernetes Services the module creates. The ProxyClass, ProxyGroup and Connector are cluster-wide, so each call of the module in a cluster needs its own prefix."
  type        = string
  nullable    = false
  default     = "materialize"
}

variable "replicas" {
  description = "Number of proxy pods in the ProxyGroup, and of connector pods when var.routes is set."
  type        = number
  nullable    = false
  default     = 2

  validation {
    condition     = var.replicas >= 1
    error_message = "replicas must be at least 1."
  }
}

variable "share_acme_account" {
  description = "Whether the proxies share one Let's Encrypt account, kept in a Secret in var.namespace, so that certificate renewals stay exempt from Let's Encrypt's rate limits when pods are replaced."
  type        = bool
  nullable    = false
  default     = true
}

variable "use_letsencrypt_staging" {
  description = "Use Let's Encrypt's staging environment, whose certificates clients don't trust. For testing without spending rate limit budget."
  type        = bool
  nullable    = false
  default     = false
}

variable "node_selector" {
  description = "Node selector for the operator and the proxy pods."
  type        = map(string)
  nullable    = false
  default     = {}
}

variable "tolerations" {
  description = "Tolerations for the operator and the proxy pods."
  type = list(object({
    key      = string
    value    = optional(string)
    operator = optional(string, "Equal")
    effect   = string
  }))
  nullable = false
  default  = []
}

variable "tailnet_dns_name" {
  description = "The tailnet's MagicDNS name, for example tail1234.ts.net. Only used to build the console_url and fqdn outputs."
  type        = string
  default     = null
}

variable "instance_namespace" {
  description = "Namespace of the Materialize instance. Required when console_service_name or sql_service_name is set."
  type        = string
  default     = null
}

variable "instance_resource_id" {
  description = "The Materialize instance's resource ID (the materialize-instance module's instance_resource_id output), which selects its console and balancerd pods. Required when console_service_name or sql_service_name is set."
  type        = string
  default     = null
}

variable "console_service_name" {
  description = "Name of the Tailscale Service for the console, without the `svc:` prefix. Clients open https://<console_service_name>.<tailnet>. Null to not publish the console."
  type        = string
  default     = null

  validation {
    condition     = var.console_service_name == null || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.console_service_name))
    error_message = "console_service_name must be a DNS label: lowercase letters, digits and hyphens."
  }

  validation {
    condition     = var.console_service_name == null || (var.instance_namespace != null && var.instance_resource_id != null)
    error_message = "instance_namespace and instance_resource_id are required when console_service_name is set."
  }
}

variable "console_backend_tls" {
  description = "Whether the console pods serve TLS, which they do when the instance has an issuer. The proxies then connect to them over HTTPS without verifying the certificate."
  type        = bool
  nullable    = false
  default     = true
}

variable "sql_service_name" {
  description = "Name of the Tailscale Service for pgwire, without the `svc:` prefix. It must differ from console_service_name. Clients connect to <sql_service_name>.<tailnet> on var.sql_port. Null to not publish pgwire."
  type        = string
  default     = null

  validation {
    condition     = var.sql_service_name == null || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.sql_service_name))
    error_message = "sql_service_name must be a DNS label: lowercase letters, digits and hyphens."
  }

  validation {
    condition     = var.sql_service_name == null || var.sql_service_name != var.console_service_name
    error_message = "sql_service_name must differ from console_service_name: each is its own Tailscale Service."
  }

  validation {
    condition     = var.sql_service_name == null || (var.instance_namespace != null && var.instance_resource_id != null)
    error_message = "instance_namespace and instance_resource_id are required when sql_service_name is set."
  }
}

variable "sql_port" {
  description = "Port the Tailscale Service exposes pgwire on. It forwards to balancerd's port 6875."
  type        = number
  nullable    = false
  default     = 6875
}

variable "routes" {
  description = "CIDRs to advertise to the tailnet as subnet routes, for clients that use the environment's private addresses or DNS names that resolve to them. Not empty creates a Connector."
  type        = list(string)
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for r in var.routes : can(cidrhost(r, 0))])
    error_message = "routes must be CIDRs."
  }
}

variable "access_sources" {
  description = "Tailnet sources (users, groups, tags) to grant access to the Tailscale Services and routes in the policy_additions output. Empty adds no grant."
  type        = list(string)
  nullable    = false
  default     = []
}

variable "create_network_policy" {
  description = "Whether to add a NetworkPolicy in the instance namespace that lets pods in var.namespace reach the console and balancerd pods. Needed when the instance namespace denies ingress by default."
  type        = bool
  nullable    = false
  default     = true
}
