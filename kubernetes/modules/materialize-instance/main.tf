# The restricted Pod Security Standard for the instance namespace. warn and
# audit are always on; enforce is gated so existing deployments can opt out.
# The version is pinned so a cluster upgrade can't tighten the policy under a
# running instance.
# See https://kubernetes.io/docs/concepts/security/pod-security-standards/#restricted
locals {
  pod_security_version = "v1.35"
  pod_security_modes   = var.pod_security_enforce ? ["enforce", "warn", "audit"] : ["warn", "audit"]
  pod_security_labels = merge([
    for mode in local.pod_security_modes : {
      "pod-security.kubernetes.io/${mode}"         = "restricted"
      "pod-security.kubernetes.io/${mode}-version" = local.pod_security_version
    }
  ]...)
}

# The certificates balancerd and the console present to clients: from an
# existing Secret when one is named, or from cert-manager via var.issuer_ref.
#
# With internal_issuer_ref set, var.issuer_ref is assumed to be a public ACME
# issuer, which can't sign single-label cluster service names, so
# "balancerd"/"console" are left out of the SANs and only the extras are used.
# The spec is dropped when that leaves no SANs, since cert-manager rejects
# Certificates without any.
#
# The operator rejects a spec with both secretName and issuerRef, so a named
# Secret drops issuerRef. Extra DNS names still go to the operator, which
# passes balancerd's to the console. Each spec is built as one merge, since
# Terraform can't choose between objects of different shapes.
locals {
  external_certificate_specs = {
    for name, cert in {
      balancerd = {
        secret_name     = var.balancerd_external_certificate_secret_name
        extra_dns_names = var.balancerd_extra_dns_names
      }
      console = {
        secret_name     = var.console_external_certificate_secret_name
        extra_dns_names = var.console_extra_dns_names
      }
      } : name => (
      cert.secret_name == null &&
      (var.issuer_ref == null || (var.internal_issuer_ref != null && length(cert.extra_dns_names) == 0))
      ) ? null : merge(
      cert.secret_name != null ? { secretName = cert.secret_name } : {},
      cert.secret_name != null && length(cert.extra_dns_names) > 0 ? { dnsNames = cert.extra_dns_names } : {},
      cert.secret_name == null ? {
        dnsNames = var.internal_issuer_ref != null ? cert.extra_dns_names : concat([name], cert.extra_dns_names)
      } : {},
      cert.secret_name == null ? { issuerRef = var.issuer_ref } : {},
    )
  }
}

# Create a namespace for this Materialize instance
resource "kubernetes_namespace" "instance" {
  count = var.create_namespace ? 1 : 0

  metadata {
    name   = var.instance_namespace
    labels = merge(var.namespace_labels, local.pod_security_labels)
  }
}

# Create a ConfigMap for system parameters
resource "kubernetes_config_map" "system_params" {
  count = var.system_parameters != null ? 1 : 0

  metadata {
    name      = "${var.instance_name}-system-params"
    namespace = var.instance_namespace
  }

  data = {
    "system-params.json" = jsonencode(var.system_parameters)
  }

  depends_on = [
    kubernetes_namespace.instance
  ]
}

# Balancerd dynamic configuration (e.g. balancerd_max_connections). Balancerd
# rereads config.json at runtime, so edits here apply without a rollout.
resource "kubernetes_config_map" "balancerd_params" {
  count = var.balancerd_parameters != null ? 1 : 0

  metadata {
    name      = "${var.instance_name}-balancerd-params"
    namespace = var.instance_namespace
  }

  data = {
    "config.json" = jsonencode(var.balancerd_parameters)
  }

  depends_on = [
    kubernetes_namespace.instance
  ]
}

# Create the Materialize instance using the kubectl_manifest resource
resource "kubectl_manifest" "materialize_instance" {
  field_manager = "terraform"
  # Client-side apply (the default). If server_side_apply is ever enabled,
  # decide whether Terraform should force field ownership (force_conflicts).


  upgrade_api_version = true

  yaml_body = jsonencode({
    apiVersion = "materialize.cloud/${var.crd_version}"
    kind       = "Materialize"
    # annotations is omitted when empty, so existing manifests are unchanged.
    metadata = merge(
      {
        name      = var.instance_name
        namespace = var.instance_namespace
      },
      length(var.annotations) > 0 ? {
        annotations = var.annotations
      } : {}
    )
    spec = merge(
      {
        environmentdImageRef         = "${var.environmentd_image_repository}:${var.environmentd_version}"
        backendSecretName            = "${var.instance_name}-materialize-backend"
        authenticatorKind            = var.authenticator_kind
        enableRbac                   = var.enable_rbac
        serviceAccountAnnotations    = var.service_account_annotations
        podLabels                    = var.pod_labels
        rolloutStrategy              = var.rollout_strategy
        forceRollout                 = var.force_rollout
        systemParameterConfigmapName = var.system_parameters != null ? "${var.instance_name}-system-params" : null

        environmentdExtraEnv = length(var.environmentd_extra_env) > 0 ? [{
          name = "MZ_SYSTEM_PARAMETER_DEFAULT"
          value = join(";", [
            for item in var.environmentd_extra_env :
            "${item.name}=${item.value}"
          ])
        }] : null

        environmentdExtraArgs = length(var.environmentd_extra_args) > 0 ? var.environmentd_extra_args : null

        environmentdResourceRequirements = {
          limits = {
            memory = var.memory_limit
          }
          requests = {
            cpu    = var.cpu_request
            memory = var.memory_request
          }
        }
        balancerdResourceRequirements = {
          limits = {
            memory = var.balancer_memory_limit
          }
          requests = {
            cpu    = var.balancer_cpu_request
            memory = var.balancer_memory_request
          }
        }

        balancerdExternalCertificateSpec = local.external_certificate_specs["balancerd"]
        consoleExternalCertificateSpec   = local.external_certificate_specs["console"]
        # Internal certs use cluster.local SANs which public ACME issuers reject,
        # so a separate internal_issuer_ref can be passed (typically a self-signed
        # cluster issuer). Falls back to issuer_ref when not set.
        internalCertificateSpec = var.issuer_ref == null ? null : {
          issuerRef = var.internal_issuer_ref != null ? var.internal_issuer_ref : var.issuer_ref
        }
      },
      # requestRollout only applies to v1alpha1
      var.crd_version == "v1alpha1" ? {
        requestRollout = var.request_rollout
      } : {},
      # Only present in operator >= v26.44; omit the key entirely so older CRDs
      # don't reject the manifest.
      var.balancerd_parameters != null ? {
        balancerdConfigmapName = kubernetes_config_map.balancerd_params[0].metadata[0].name
      } : {},
      # Only present in operator >= v26.49; omit unset probes so older CRDs
      # don't reject the manifest and the v1 rollout hash is unchanged.
      var.environmentd_readiness_probe != null ? {
        environmentdReadinessProbe = var.environmentd_readiness_probe
      } : {},
      var.environmentd_liveness_probe != null ? {
        environmentdLivenessProbe = var.environmentd_liveness_probe
      } : {},
      var.environmentd_startup_probe != null ? {
        environmentdStartupProbe = var.environmentd_startup_probe
      } : {},
      # Omitted when unset, so the operator keeps choosing it and existing
      # manifests are unchanged.
      var.environment_id != null ? {
        environmentId = var.environment_id
      } : {},
      # Only present in operator >= v26.54; omitted when unset so older CRDs
      # don't reject the manifest.
      var.additional_trust_bundle != null ? {
        additionalTrustBundle = {
          for k, ref in {
            configMapKeyRef = var.additional_trust_bundle.config_map_key_ref
            secretKeyRef    = var.additional_trust_bundle.secret_key_ref
          } : k => ref if ref != null
        }
      } : {}
    )
  })

  wait_for {
    field {
      key        = "status.resourceId"
      value      = ".*"
      value_type = "regex"
    }
  }

  # Deletes in the foreground and blocks until the instance's pods are gone,
  # so nothing is still writing to the backends when they are destroyed.
  wait = true

  # Must outlast balancerd's termination grace period.
  timeouts {
    delete = "15m"
  }

  depends_on = [
    kubernetes_secret.materialize_backend,
    kubernetes_namespace.instance,
    kubernetes_config_map.system_params,
    kubernetes_config_map.balancerd_params,
  ]
}

# Create a secret with connection information for the Materialize instance
resource "kubernetes_secret" "materialize_backend" {
  metadata {
    name      = "${var.instance_name}-materialize-backend"
    namespace = var.instance_namespace
  }

  data = merge(
    {
      metadata_backend_url = var.metadata_backend_url
      persist_backend_url  = var.persist_backend_url
      license_key          = var.license_key == null ? "" : var.license_key
    },
    contains(["Password", "Sasl", "Oidc"], var.authenticator_kind) && var.external_login_password_mz_system != null ? {
      external_login_password_mz_system = var.external_login_password_mz_system
    } : {}
  )

  depends_on = [
    kubernetes_namespace.instance
  ]
}

# Retrieve the resource ID of the Materialize instance
data "kubernetes_resource" "materialize_instance" {
  api_version = "materialize.cloud/${var.crd_version}"
  kind        = "Materialize"
  metadata {
    name      = var.instance_name
    namespace = var.instance_namespace
  }

  depends_on = [
    kubectl_manifest.materialize_instance
  ]
}

# Allow egress to kube-system (DNS, metrics-server, etc.)
resource "kubernetes_network_policy_v1" "allow_kube_system_egress" {
  count = var.enable_network_policies ? 1 : 0

  metadata {
    name      = "allow-kube-system-egress"
    namespace = var.instance_namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "kube-system"
          }
        }
      }
    }
  }

  depends_on = [kubernetes_namespace.instance]
}

# Allow ingress from monitoring namespace (Prometheus scraping)
resource "kubernetes_network_policy_v1" "allow_monitoring_ingress" {
  count = var.enable_network_policies ? 1 : 0

  metadata {
    name      = "allow-monitoring-ingress"
    namespace = var.instance_namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.monitoring_namespace
          }
        }
      }
    }
  }

  depends_on = [kubernetes_namespace.instance]
}

# Allow egress to Kubernetes API server
# The API server is outside the cluster, so we need
# to allow HTTPS egress to the control plane IP. Using 0.0.0.0/0 on port 443
# allows the operator to reach the API server regardless of its IP since API 
# Server IP might change dynamically, hence 0.0.0.0/0 is used
resource "kubernetes_network_policy_v1" "allow_api_server_egress" {
  count = var.enable_network_policies ? 1 : 0

  metadata {
    name      = "allow-api-server-egress"
    namespace = var.instance_namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        ip_block {
          cidr = "0.0.0.0/0"
        }
      }
      ports {
        protocol = "TCP"
        port     = 443
      }
    }
  }

  depends_on = [kubernetes_namespace.instance]
}

# Egress from this namespace to the Ory namespace, for OIDC discovery and the
# JWKS: Hydra's public port, or the single-domain proxy in front of it. The pod
# labels are the ones the ory-stack module deploys them with.
resource "kubernetes_network_policy_v1" "allow_ory_egress" {
  count = var.enable_network_policies && var.ory_namespace != null ? 1 : 0

  metadata {
    name      = "allow-ory-egress"
    namespace = var.instance_namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.ory_namespace
          }
        }
        pod_selector {
          match_labels = {
            "app.kubernetes.io/name"     = "hydra"
            "app.kubernetes.io/instance" = "hydra"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = 4444
      }
    }

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.ory_namespace
          }
        }
        pod_selector {
          match_labels = {
            "app.kubernetes.io/name" = "ory-single-domain-proxy"
          }
        }
      }
      ports {
        protocol = "TCP"
        port     = 8443
      }
    }
  }

  depends_on = [kubernetes_namespace.instance]
}
