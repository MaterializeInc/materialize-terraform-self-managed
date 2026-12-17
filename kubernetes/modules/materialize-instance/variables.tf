variable "crd_version" {
  description = "CRD API version to use for the Materialize instance (v1alpha1 or v1). We recommend v1, but default to v1alpha1 for backwards compatibility. We will change this default in an upcoming major release."
  type        = string
  default     = "v1"
  nullable    = false

  validation {
    condition     = contains(["v1alpha1", "v1"], var.crd_version)
    error_message = "CRD version must be either 'v1alpha1' or 'v1'"
  }
}

variable "instance_name" {
  description = "Name of the Materialize instance"
  type        = string
  nullable    = false
}

variable "create_namespace" {
  description = "Whether to create the Kubernetes namespace. Set to false if the namespace already exists."
  type        = bool
  default     = true
  nullable    = false
}

variable "namespace_labels" {
  description = "Extra labels for the namespace, for example to match ory-stack's materialize_namespace_labels. Only applies when create_namespace is true."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "pod_security_enforce" {
  description = "Enforce the restricted Pod Security Standard on the instance namespace, so Kubernetes rejects pods that don't meet it. The namespace always warns and audits against restricted. Only applies when create_namespace is true."
  type        = bool
  default     = true
  nullable    = false
}

variable "instance_namespace" {
  description = "Kubernetes namespace for the instance."
  type        = string
  nullable    = false
}

variable "metadata_backend_url" {
  description = "PostgreSQL connection URL for metadata backend"
  type        = string
  sensitive   = true
  nullable    = false
}

variable "persist_backend_url" {
  description = "S3 connection URL for persist backend"
  type        = string
  nullable    = false
}

variable "license_key" {
  description = "Materialize license key"
  type        = string
  default     = null
  sensitive   = true
}

variable "environment_id" {
  description = "UUID for the instance's spec.environmentId, which locates its catalog in the persist backend. Null lets the operator take it from the license key, or generate a random one when the key carries none. Set it to recreate an instance on existing data, for example in a new cluster or region, to the value the old instance runs with (`kubectl get materialize <name> -n <namespace> -o jsonpath='{.spec.environmentId}'`); a different UUID boots an empty environment next to that data. It must match the license key's environment ID when the key carries one. Never change it on a running instance."
  type        = string
  default     = null

  validation {
    condition     = var.environment_id == null ? true : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.environment_id))
    error_message = "environment_id must be a UUID, such as 0b5e6c2e-3f1a-4c6d-9e8f-1a2b3c4d5e6f."
  }
}

variable "annotations" {
  description = "Annotations for the Materialize resource itself. Set `materialize.cloud/last-known-active-generation` to the old resource's `status.activeGeneration` when recreating an instance on existing data, for example after restoring a backup, so that the operator deploys the next generation and not generation 1, which the existing catalog fences out. The operator reads that annotation only when it first creates the resource's status, so it must be set when the resource is created; leaving it set or removing it later has no effect."
  type        = map(string)
  default     = {}
  nullable    = false
}

# Environmentd Configuration
variable "environmentd_version" {
  description = "Version of environmentd to use"
  type        = string
  default     = "v26.54.0" # META: mz version
  nullable    = false
}

variable "environmentd_image_repository" {
  description = <<-EOT
    Image repository for environmentd, without a tag. Override this to pull
    Materialize images from a mirror or pull-through cache instead of Docker Hub,
    for example "myregistry.example.com/materialize/environmentd".

    The operator derives the clusterd, balancerd, and console image references
    from this one by reusing everything before the final "/", so overriding this
    redirects those images as well. The mirror must therefore host all four
    images as siblings under one path; the final path segment is the only part
    that varies.

    Note that the console image tag is not derived from environmentd_version. It
    follows the operator image tag, so a mirror must also stock the console image
    at the operator's version.
  EOT
  type        = string
  default     = "materialize/environmentd"
  nullable    = false

  validation {
    condition = alltrue([
      length(var.environmentd_image_repository) > 0,
      !can(regex("\\s|://", var.environmentd_image_repository)),
      length(reverse(split("/", var.environmentd_image_repository))[0]) > 0,
      !can(regex("[:@]", reverse(split("/", var.environmentd_image_repository))[0])),
    ])
    error_message = "environmentd_image_repository must be a repository path with no tag, digest, whitespace, URL scheme, or trailing slash, for example \"myregistry.example.com/materialize/environmentd\". Use environmentd_version to set the tag."
  }
}

variable "environmentd_extra_env" {
  description = "Extra environment variables for environmentd"
  type = list(object({
    name  = string
    value = string
  }))
  default = []
}

variable "environmentd_extra_args" {
  description = "Extra command line arguments for environmentd"
  type        = list(string)
  default     = []
}

# Resource Requirements
variable "cpu_request" {
  description = "CPU request for environmentd"
  type        = string
  default     = "1"
  nullable    = false
}

variable "memory_request" {
  description = "Memory request for environmentd"
  type        = string
  default     = "4095Mi"
  nullable    = false
}

variable "memory_limit" {
  description = "Memory limit for environmentd"
  type        = string
  default     = "4Gi"
  nullable    = false
}

# Rollout Configuration
variable "rollout_strategy" {
  description = "Strategy to use for rollouts"
  type        = string
  default     = "WaitUntilReady"
  nullable    = false
  validation {
    condition     = contains(["WaitUntilReady", "ImmediatelyPromoteCausingDowntime", "ManuallyPromote"], var.rollout_strategy)
    error_message = "Rollout strategy must be 'WaitUntilReady', 'ImmediatelyPromoteCausingDowntime', or 'ManuallyPromote'"
  }
}

variable "request_rollout" {
  description = "UUID to request a rollout (v1alpha1 only, ignored for v1)"
  type        = string
  default     = "00000000-0000-0000-0000-000000000001"

  validation {
    condition     = (var.request_rollout == null && var.crd_version != "v1alpha1") || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.request_rollout))
    error_message = "Request rollout must be a valid UUID in the format xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  }
}

variable "force_rollout" {
  description = "UUID to force a rollout"
  type        = string
  default     = "00000000-0000-0000-0000-000000000001"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.force_rollout))
    error_message = "Force rollout must be a valid UUID in the format xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  }
}

# Balancer Resource Requirements
variable "balancer_memory_request" {
  description = "Memory request for balancer"
  type        = string
  default     = "256Mi"
  nullable    = false
}

variable "balancer_memory_limit" {
  description = "Memory limit for balancer"
  type        = string
  default     = "256Mi"
  nullable    = false
}

variable "balancer_cpu_request" {
  description = "CPU request for balancer"
  type        = string
  default     = "100m"
  nullable    = false
}

variable "authenticator_kind" {
  description = "Kind of authenticator to use for Materialize instance"
  type        = string
  default     = "None"
  nullable    = false
  validation {
    condition     = contains(["None", "Password", "Sasl", "Oidc"], var.authenticator_kind)
    error_message = "Authenticator kind must be one of: 'None', 'Password', 'Sasl', or 'Oidc'"
  }
}

variable "enable_rbac" {
  description = "Enable role-based access control (sets spec.enableRbac on the Materialize CR). Defaults to true for a secure-by-default posture. When false, the operator launches environmentd with enable_rbac_checks=false and privilege checks are not enforced."
  type        = bool
  default     = true
  nullable    = false
}

variable "external_login_password_mz_system" {
  description = "Password for external login to mz_system. Must be set if authenticator_kind is 'Password', 'Sasl', or 'Oidc'."
  type        = string
  default     = null
  sensitive   = true
}

variable "service_account_annotations" {
  description = "Annotations for the service account associated with the materialize instance. Useful for IAM roles assigned to the service account."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "pod_labels" {
  description = "Labels for the materialize instance pod"
  type        = map(string)
  default     = {}
  nullable    = false
}


variable "issuer_ref" {
  description = "Default cert-manager (Cluster)Issuer used for the instance's TLS certificates. Used for both the external (browser-facing) certs and the internal mTLS certs unless overridden by var.internal_issuer_ref."
  type = object({
    name = string
    kind = string
  })
  default = null
}

variable "internal_issuer_ref" {
  description = "Optional override for the issuer used to sign cluster-internal mTLS certs (those with *.cluster.local SANs). Required when var.issuer_ref points at a public ACME issuer such as Let's Encrypt, since public CAs cannot sign cluster.local. When this is set, the short cluster service names ('balancerd', 'console') are also stripped from the external cert SANs because public ACME issuers reject single-label domains. When null, var.issuer_ref is used for both internal and external certs."
  type = object({
    name = string
    kind = string
  })
  default = null
}

variable "console_extra_dns_names" {
  description = "Additional DNS names to include in the console TLS certificate. Useful when the console is exposed via an external hostname (e.g., materialize.internal.example.com)."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "balancerd_extra_dns_names" {
  description = "Additional DNS names to include in the balancerd TLS certificate. Useful when balancerd is exposed via an external hostname."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "balancerd_external_certificate_secret_name" {
  description = "Name of an existing Secret in the instance namespace holding the certificate balancerd presents to clients, as `tls.crt` and `tls.key` (a `kubernetes.io/tls` Secret). Replaces the cert-manager Certificate that var.issuer_ref would otherwise request for balancerd; var.balancerd_extra_dns_names is still passed to the operator. balancerd reloads the certificate when the Secret changes. Requires an operator with MaterializeInc/materialize#41029's `secretName` support. Null uses var.issuer_ref."
  type        = string
  default     = null

  validation {
    condition     = var.balancerd_external_certificate_secret_name != ""
    error_message = "balancerd_external_certificate_secret_name must not be empty; use null to leave it unset."
  }
}

variable "console_external_certificate_secret_name" {
  description = "Name of an existing Secret in the instance namespace holding the certificate the console presents to browsers, as `tls.crt` and `tls.key` (a `kubernetes.io/tls` Secret). Replaces the cert-manager Certificate that var.issuer_ref would otherwise request for the console. The operator rolls the console when the Secret changes. Requires an operator with MaterializeInc/materialize#41029's `secretName` support. Null uses var.issuer_ref."
  type        = string
  default     = null

  validation {
    condition     = var.console_external_certificate_secret_name != ""
    error_message = "console_external_certificate_secret_name must not be empty; use null to leave it unset."
  }
}

variable "additional_trust_bundle" {
  description = "PEM CA certificates that environmentd and clusterd trust for outbound TLS, in addition to the CAs in their image, for example an OIDC provider or object store with a private or self-signed CA. Set exactly one of config_map_key_ref or secret_key_ref, naming a key in a ConfigMap or Secret in the instance namespace; only that key is mounted. Sets spec.additionalTrustBundle. Requires operator and instance v26.54 or later. Changes take effect when the pods restart. Null trusts only the image's CAs."
  type = object({
    config_map_key_ref = optional(object({
      name = string
      key  = string
    }))
    secret_key_ref = optional(object({
      name = string
      key  = string
    }))
  })
  default = null

  validation {
    condition     = var.additional_trust_bundle == null || (var.additional_trust_bundle.config_map_key_ref == null) != (var.additional_trust_bundle.secret_key_ref == null)
    error_message = "additional_trust_bundle must set exactly one of config_map_key_ref and secret_key_ref."
  }
}

variable "system_parameters" {
  description = "System parameters to configure for the Materialize instance. These are passed via a ConfigMap. Common parameters include max_connections, allowed_cluster_replica_sizes, max_clusters, max_sources, max_sinks. Set to null to skip creating the ConfigMap."
  type        = map(string)
  default     = {}
}

variable "balancerd_parameters" {
  description = "Balancerd dynamic configuration for the Materialize instance, written as config.json to a ConfigMap referenced by spec.balancerdConfigmapName. Values keep their JSON types and must match the setting's type (numbers and bools unquoted), e.g. { balancerd_max_connections = 250 }. Requires operator and instance v26.44 or later. Set to null to skip creating the ConfigMap."
  type        = any
  default     = null

  validation {
    condition     = var.balancerd_parameters == null || can(keys(var.balancerd_parameters))
    error_message = "balancerd_parameters must be an object (map) of settings"
  }
}

variable "environmentd_readiness_probe" {
  description = "Overrides for the environmentd readiness probe, as a Kubernetes Probe object in camelCase (sets spec.environmentdReadinessProbe), e.g. { periodSeconds = 5 }. Only the fields set here change: the rest, including the operator's TCP check against the SQL port, are kept from the operator default. Setting a handler (exec, grpc, httpGet or tcpSocket) replaces the default handler. On the v1 CRD, changing this triggers a rollout. Requires operator and instance v26.49 or later. Set to null to use the operator default."
  type        = any
  default     = null

  validation {
    condition     = var.environmentd_readiness_probe == null || try(length(setintersection(keys(var.environmentd_readiness_probe), ["exec", "grpc", "httpGet", "tcpSocket"])) <= 1, false)
    error_message = "environmentd_readiness_probe must be an object that sets at most one of exec, grpc, httpGet or tcpSocket"
  }
}

variable "environmentd_liveness_probe" {
  description = "Overrides for the environmentd liveness probe (sets spec.environmentdLivenessProbe), e.g. { failureThreshold = 60 }. Same semantics as environmentd_readiness_probe."
  type        = any
  default     = null

  validation {
    condition     = var.environmentd_liveness_probe == null || try(length(setintersection(keys(var.environmentd_liveness_probe), ["exec", "grpc", "httpGet", "tcpSocket"])) <= 1, false)
    error_message = "environmentd_liveness_probe must be an object that sets at most one of exec, grpc, httpGet or tcpSocket"
  }
}

variable "environmentd_startup_probe" {
  description = "Startup probe for environmentd (sets spec.environmentdStartupProbe), e.g. { failureThreshold = 360 }. Same semantics as environmentd_readiness_probe, except that there is no startup probe unless this or the operator default sets one."
  type        = any
  default     = null

  validation {
    condition     = var.environmentd_startup_probe == null || try(length(setintersection(keys(var.environmentd_startup_probe), ["exec", "grpc", "httpGet", "tcpSocket"])) <= 1, false)
    error_message = "environmentd_startup_probe must be an object that sets at most one of exec, grpc, httpGet or tcpSocket"
  }
}

variable "enable_network_policies" {
  description = "Enable default-deny-ingress network policy for the instance namespace. Helm chart creates specific allow policies."
  type        = bool
  default     = true
  nullable    = false
}

variable "monitoring_namespace" {
  description = "Namespace where monitoring resources (Prometheus) are installed. Used for network policy to allow metrics scraping."
  type        = string
  default     = "monitoring"
  nullable    = false
}

variable "ory_namespace" {
  description = "Namespace of the Ory stack. When set, creates a NetworkPolicy allowing pods in this instance's namespace to reach Hydra's public port (4444) and the ory-stack single-domain proxy (8443) in that namespace, for OIDC discovery and the JWKS. Set to null for non-enterprise deployments."
  type        = string
  default     = null
}
