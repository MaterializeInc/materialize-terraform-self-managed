/**
 * # Tailscale operator for Materialize
 *
 * Installs the [Tailscale Kubernetes operator](https://tailscale.com/docs/kubernetes-operator)
 * and declares what a Materialize environment needs to be reachable from a
 * tailnet, so its load balancers can stay internal or be dropped. The proxies
 * run as pods in the cluster, so the module works the same on EKS, AKS and
 * GKE.
 *
 * It covers two ways for clients to reach the environment. One deployment can
 * use both.
 *
 * - **Service names** (`console_service_name`, `sql_service_name`). A
 *   ProxyGroup of proxy pods hosts two Tailscale Services: the console over
 *   HTTPS at `<console_service_name>.<tailnet>` with a certificate the
 *   replicas share, and pgwire as TCP at `<sql_service_name>.<tailnet>` with
 *   TLS end to end to balancerd. This fits self-managed deployments.
 * - **Subnet routes** (`routes`). A Connector advertises private addresses,
 *   and clients use those addresses or DNS names that resolve to them. This
 *   fits environments that already have DNS names and certificates for
 *   private load balancers.
 *
 * The module does not change the tailnet policy. Merge its `policy_additions`
 * output into the policy before applying. The tailnet needs MagicDNS, and
 * HTTPS certificates for the console.
 *
 * Nothing in this repository uses the module by default. See
 * [Private access over Tailscale](../../../README.md#private-access-over-tailscale)
 * for how it compares with running connectors on VMs.
 *
 * ## Operator credentials
 *
 * The operator can authenticate with
 * [workload identity federation](https://tailscale.com/docs/kubernetes-operator/manage-and-configure/workload-identity-federation):
 * Tailscale trusts the cluster's service account token issuer, and no secret
 * is stored. Create a federated identity whose issuer is the cluster's OIDC
 * issuer and whose subject is this module's `operator_subject` output, then
 * pass its client ID and audience. Tailscale has to be able to fetch the
 * issuer's keys from the internet. EKS, AKS (with the OIDC issuer enabled)
 * and GKE publish them at a public URL.
 *
 * ```hcl
 * resource "tailscale_federated_identity" "operator" {
 *   description = "Tailscale operator"
 *   scopes      = ["auth_keys", "devices:core", "services"]
 *   tags        = ["tag:k8s-operator"]
 *   issuer      = "<the cluster's OIDC issuer URL>"
 *   subject     = "system:serviceaccount:tailscale:operator"
 * }
 *
 * module "tailscale_operator" {
 *   source = "../../../kubernetes/modules/tailscale-operator"
 *
 *   oauth_client_id = tailscale_federated_identity.operator.id
 *   oauth_audience  = tailscale_federated_identity.operator.audience
 *
 *   instance_namespace   = module.materialize_instance.instance_namespace
 *   instance_resource_id = module.materialize_instance.instance_resource_id
 *   console_service_name = "materialize"
 *   sql_service_name     = "materialize-sql"
 *   tailnet_dns_name     = "tail1234.ts.net"
 *
 *   # Adds a grant for these users, groups or tags to policy_additions.
 *   access_sources = ["group:data"]
 * }
 *
 * output "tailscale_policy_additions" {
 *   value = module.tailscale_operator.policy_additions
 * }
 * ```
 *
 * For `sslmode=verify-full`, balancerd's certificate has to include the
 * pgwire name. Add it to the `materialize-instance` module's
 * `balancerd_extra_dns_names` only if the instance's issuer is a private CA.
 * A public ACME issuer, such as the Let's Encrypt cluster issuer, can't
 * validate a tailnet name, so the whole certificate would fail to issue,
 * including the names that worked before. With a public issuer, leave the
 * certificate alone and have clients verify one of its existing names:
 * libpq takes the certificate's name in `host` and the tailnet address in
 * `hostaddr`. If the console signs users in through an identity provider,
 * register the console URL with it as well.
 *
 * To advertise routes instead of, or as well as, the service names:
 *
 * ```hcl
 * module "tailscale_operator" {
 *   source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/tailscale-operator?ref=<version>"
 *
 *   oauth_client_id = "<client ID>"
 *   oauth_audience  = "<audience>"
 *
 *   # The private addresses of the console, SQL and sign-in names.
 *   routes = ["10.0.0.10/32", "10.0.0.11/32", "10.0.0.12/32", "10.0.0.13/32"]
 * }
 * ```
 *
 * Linux clients need `tailscale set --accept-routes`.
 *
 * ## More than one instance in a cluster
 *
 * The operator is one per cluster. For each further instance, call the module
 * again with `install_operator = false` and its own `name_prefix`, since the
 * ProxyClass, ProxyGroup and Connector are cluster-wide. Make that call depend
 * on the one that installs the operator, so its resources are created after
 * the operator and destroyed before it.
 *
 * ```hcl
 * module "tailscale_second_instance" {
 *   source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/tailscale-operator?ref=<version>"
 *
 *   install_operator = false
 *   name_prefix      = "analytics"
 *
 *   instance_namespace   = module.analytics_instance.instance_namespace
 *   instance_resource_id = module.analytics_instance.instance_resource_id
 *   console_service_name = "analytics"
 *   sql_service_name     = "analytics-sql"
 *
 *   depends_on = [module.tailscale_operator]
 * }
 * ```
 *
 * ## Things to know
 *
 * - The proxy and connector pods run privileged, so the cluster must allow
 *   privileged pods. GKE Autopilot and EKS Fargate don't.
 * - Tailscale documents that with Cilium replacing kube-proxy, pgwire and
 *   routes to Service addresses need Cilium's socket load balancer limited to
 *   the host namespace (`socketLB.hostNamespaceOnly`). The console is not
 *   affected. Whether GKE Dataplane V2, where that setting can't be changed,
 *   is affected is not established. Test pgwire and routes before relying on
 *   them there.
 * - Each new console name costs one Let's Encrypt certificate, which the
 *   replicas share. The first connection waits for it and can time out.
 * - The console and pgwire have different names, because the operator makes
 *   one Tailscale Service per Ingress or Service.
 * - The names and tags of Tailscale Services and devices can't be changed in
 *   place. Changing them replaces the Kubernetes objects.
 */

locals {
  publish_console = var.console_service_name != null
  publish_sql     = var.sql_service_name != null
  proxy_group     = local.publish_console || local.publish_sql
  connector       = length(var.routes) > 0

  namespace = var.install_operator && var.create_namespace ? kubernetes_namespace.this[0].metadata[0].name : var.namespace

  proxy_class_name = var.name_prefix
  proxy_group_name = "${var.name_prefix}-ingress"

  # Pod labels the ProxyClass adds, for selecting the proxies, for example in
  # a PodDisruptionBudget.
  proxy_pod_labels = {
    "app.kubernetes.io/part-of" = "${var.name_prefix}-tailscale"
  }

  tolerations = [
    for t in var.tolerations : {
      for k, v in t : k => v if v != null
    }
  ]

  # The console pods serve port 8080. The operator picks the backend protocol
  # from the Service port: HTTPS without certificate verification when the
  # port is 443 or named "https", and HTTP otherwise.
  console_backend_port = var.console_backend_tls ? 443 : 80

  sql_ports     = local.publish_sql ? ["tcp:${var.sql_port}"] : []
  console_ports = local.publish_console ? ["tcp:443"] : []

  values = {
    oauth = merge(
      { clientId = var.oauth_client_id },
      var.oauth_audience != null ? { audience = var.oauth_audience } : {},
    )
    operatorConfig = {
      hostname             = var.operator_hostname
      defaultTags          = [var.operator_tag]
      sharedACMEAccountKey = var.share_acme_account
      nodeSelector         = merge({ "kubernetes.io/os" = "linux" }, var.node_selector)
      tolerations          = local.tolerations
    }
    proxyConfig = {
      # A comma-separated string in the chart.
      defaultTags = join(",", var.proxy_tags)
    }
  }
}

resource "kubernetes_namespace" "this" {
  count = var.install_operator && var.create_namespace ? 1 : 0

  metadata {
    name = var.namespace
    labels = {
      # The proxies run privileged.
      "pod-security.kubernetes.io/enforce" = "privileged"
    }
  }
}

resource "helm_release" "operator" {
  count = var.install_operator ? 1 : 0

  # The operator is a singleton for the cluster, so no name prefix here. The
  # release name also fixes the service account name ("operator") that
  # workload identity federation matches on.
  name       = "tailscale-operator"
  namespace  = local.namespace
  repository = "https://pkgs.tailscale.com/helmcharts"
  chart      = "tailscale-operator"
  version    = var.chart_version
  timeout    = var.install_timeout

  values = [yamlencode(local.values)]

  dynamic "set_sensitive" {
    for_each = var.oauth_client_secret != null ? [1] : []
    content {
      name  = "oauth.clientSecret"
      value = var.oauth_client_secret
      type  = "string"
    }
  }
}

# Applied to the ProxyGroup and the Connector. Always created, so that
# settings can change later without moving the proxies to a new class.
resource "kubectl_manifest" "proxy_class" {
  count = local.proxy_group || local.connector ? 1 : 0

  yaml_body = jsonencode({
    apiVersion = "tailscale.com/v1alpha1"
    kind       = "ProxyClass"
    metadata = {
      name = local.proxy_class_name
    }
    spec = merge(
      {
        statefulSet = {
          pod = merge(
            { labels = local.proxy_pod_labels },
            length(var.node_selector) > 0 ? { nodeSelector = var.node_selector } : {},
            length(local.tolerations) > 0 ? { tolerations = local.tolerations } : {},
          )
        }
      },
      var.use_letsencrypt_staging ? { useLetsEncryptStagingEnvironment = true } : {},
    )
  })

  depends_on = [helm_release.operator]
}

# The proxies that host the Tailscale Services for the console and pgwire.
resource "kubectl_manifest" "proxy_group" {
  count = local.proxy_group ? 1 : 0

  yaml_body = jsonencode({
    apiVersion = "tailscale.com/v1alpha1"
    kind       = "ProxyGroup"
    metadata = {
      name = local.proxy_group_name
    }
    spec = {
      type       = "ingress"
      replicas   = var.replicas
      tags       = var.proxy_tags
      proxyClass = kubectl_manifest.proxy_class[0].name
    }
  })

  # The operator puts a finalizer on the ProxyGroup and clears it once it
  # has removed the proxies' devices from the tailnet. Waiting for that keeps
  # the operator installed until then: otherwise the destroy can uninstall
  # the chart first, leaving this stuck in Terminating, the chart's CRDs
  # hanging, and the devices in the tailnet. If the operator is already
  # gone, clear the finalizer by hand and destroy again:
  #   kubectl patch proxygroup <name> --type=merge -p '{"metadata":{"finalizers":[]}}'
  wait = true

  timeouts {
    delete = "5m"
  }
}

# A Service of the module's own in front of the console pods, so that the
# port the Ingress points at tells the operator which protocol to use.
resource "kubernetes_service_v1" "console" {
  count = local.publish_console ? 1 : 0

  metadata {
    name      = "${var.name_prefix}-tailscale-console"
    namespace = var.instance_namespace
  }

  spec {
    type = "ClusterIP"

    selector = {
      "materialize.cloud/name" = "mz${var.instance_resource_id}-console"
    }

    port {
      name        = var.console_backend_tls ? "https" : "http"
      port        = local.console_backend_port
      target_port = 8080
      protocol    = "TCP"
    }
  }
}

# The console: HTTPS on the Tailscale Service, with a Let's Encrypt
# certificate the replicas share.
resource "kubernetes_ingress_v1" "console" {
  count = local.publish_console ? 1 : 0

  metadata {
    name      = "${var.name_prefix}-tailscale-console"
    namespace = var.instance_namespace
    annotations = {
      "tailscale.com/proxy-group" = kubectl_manifest.proxy_group[0].name
    }
  }

  spec {
    ingress_class_name = "tailscale"

    tls {
      hosts = [var.console_service_name]
    }

    rule {
      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = kubernetes_service_v1.console[0].metadata[0].name
              port {
                number = local.console_backend_port
              }
            }
          }
        }
      }
    }
  }

  # The address appears only once the tailnet policy lets the proxies host
  # the Tailscale Service, so don't block the apply on it.
  wait_for_load_balancer = false
}

# pgwire: TCP on its own Tailscale Service, forwarded to balancerd. TLS stays
# end to end between the client and balancerd.
resource "kubernetes_service_v1" "sql" {
  count = local.publish_sql ? 1 : 0

  metadata {
    name      = "${var.name_prefix}-tailscale-sql"
    namespace = var.instance_namespace
    annotations = {
      "tailscale.com/proxy-group" = kubectl_manifest.proxy_group[0].name
      "tailscale.com/hostname"    = var.sql_service_name
    }
  }

  spec {
    type                = "LoadBalancer"
    load_balancer_class = "tailscale"
    # No cloud load balancer backs this Service, so it needs no node ports.
    allocate_load_balancer_node_ports = false

    selector = {
      "materialize.cloud/name" = "mz${var.instance_resource_id}-balancerd"
    }

    port {
      name        = "sql"
      port        = var.sql_port
      target_port = 6875
      protocol    = "TCP"
    }
  }

  wait_for_load_balancer = false
}

# Subnet routers for the routes. With more than one replica, each advertises
# the same routes and clients fail over between them.
resource "kubectl_manifest" "connector" {
  count = local.connector ? 1 : 0

  yaml_body = jsonencode({
    apiVersion = "tailscale.com/v1alpha1"
    kind       = "Connector"
    metadata = {
      name = "${var.name_prefix}-routes"
    }
    spec = {
      replicas       = var.replicas
      hostnamePrefix = "${var.name_prefix}-routes"
      tags           = var.proxy_tags
      proxyClass     = kubectl_manifest.proxy_class[0].name
      subnetRouter = {
        advertiseRoutes = var.routes
      }
    }
  })

  # As for the ProxyGroup: wait for the operator to remove the connectors'
  # devices and clear its finalizer before the chart can be uninstalled.
  wait = true

  timeouts {
    delete = "5m"
  }
}

# The instance namespace denies ingress by default when the instance module's
# network policies are on. This lets the proxies reach the console and
# balancerd pods. It only adds an allowance, so it is harmless without them.
resource "kubernetes_network_policy_v1" "allow_proxies" {
  count = local.proxy_group && var.create_network_policy ? 1 : 0

  metadata {
    name      = "${var.name_prefix}-allow-tailscale-proxies"
    namespace = var.instance_namespace
  }

  spec {
    pod_selector {
      match_expressions {
        key      = "materialize.cloud/name"
        operator = "In"
        values = [
          "mz${var.instance_resource_id}-console",
          "mz${var.instance_resource_id}-balancerd",
        ]
      }
    }

    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.namespace
          }
        }
      }

      ports {
        port     = 8080
        protocol = "TCP"
      }
      ports {
        port     = 6875
        protocol = "TCP"
      }
    }
  }

  depends_on = [helm_release.operator]
}
