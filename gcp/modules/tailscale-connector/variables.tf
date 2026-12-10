variable "project_id" {
  description = "GCP project to run the connectors in."
  type        = string
}

variable "region" {
  description = "Region for the connector instance group."
  type        = string
}

variable "name_prefix" {
  description = "Prefix for resource names. The service account ID is \"<name_prefix>-tailscale\", which must fit GCP's 30-character limit, so at most 20 characters."
  type        = string

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,18}[a-z0-9])?$", var.name_prefix))
    error_message = "name_prefix must be 1-20 characters of lowercase letters, digits, and hyphens, starting with a letter and not ending with a hyphen."
  }
}

variable "network" {
  description = "Name or self link of the VPC network the connectors join. It needs outbound internet access (for example Cloud NAT)."
  type        = string
}

variable "network_project_id" {
  description = "Project that owns the network, for its health-check firewall rule. Null means project_id; set it for a Shared VPC host project."
  type        = string
  default     = null
}

variable "subnetwork" {
  description = "Name or self link of the subnetwork the connectors join. It must be able to reach the Materialize load balancers."
  type        = string
}

variable "tailscale_client_id" {
  description = "Federated identity client ID the connectors log in with, from tailscale/modules/service."
  type        = string
}

variable "tailscale_audience" {
  description = "Audience the connectors request their Google ID tokens for, from tailscale/modules/service."
  type        = string
}

variable "tags" {
  description = "Tailscale tags the connectors advertise. They must match the federated identity's tags."
  type        = list(string)
}

variable "serve_config" {
  description = "Tailscale serve config (JSON) the connectors apply, from tailscale/modules/service."
  type        = string
}

variable "routes" {
  description = "Optional CIDRs the connectors also advertise as subnet routes. Routing needs kernel networking, so the connectors then run with NET_ADMIN and forward on the host."
  type        = list(string)
  default     = []
}

variable "replicas" {
  description = "Number of connector VMs, each in its own zone, when zones is null. Each hosts the service; 2 or more keeps it up through updates and a VM or zone loss."
  type        = number
  default     = 2
}

variable "machine_type" {
  description = "Machine type for connector VMs."
  type        = string
  default     = "e2-small"
}

variable "tailscale_image" {
  description = "Tailscale container image."
  type        = string
  default     = "ghcr.io/tailscale/tailscale:v1.106.4"
}

variable "labels" {
  description = "Labels applied to connector resources."
  type        = map(string)
  default     = {}
}

variable "zones" {
  description = "Zones to run the connectors in, one connector per zone; the first is updated before the others. Null runs var.replicas connectors in the region's first zones."
  type        = list(string)
  default     = null

  validation {
    condition     = var.zones == null || length(coalesce(var.zones, [])) > 0
    error_message = "zones must not be empty."
  }
}

variable "health_check_port" {
  description = "Port the connectors serve Tailscale's /healthz on, for autohealing. Only Google's health-check ranges are admitted to it."
  type        = number
  default     = 9002
}

variable "autohealing_initial_delay" {
  description = "Seconds after a VM starts before failed health checks can recreate it. Covers boot, pulling the image and joining the tailnet."
  type        = number
  default     = 300
}
