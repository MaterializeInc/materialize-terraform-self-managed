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
 * for an overview.
 *
 * ## Prerequisites
 *
 * - A tailnet with MagicDNS enabled, and HTTPS certificates enabled if you
 *   publish the console.
 * - Permission to edit the tailnet policy. The module never edits it. It
 *   outputs the entries to add (`policy_additions`).
 * - Credentials for the operator: a federated identity or an OAuth client.
 *   See the next section.
 * - Access to the cluster's Kubernetes API from where Terraform runs, with
 *   the `kubernetes`, `helm` and `kubectl` providers configured for it.
 * - A cluster that allows privileged pods, with outbound internet access
 *   for the proxies.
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
 * ## Self-managed
 *
 * This adds tailnet access to a deployment built from this repository's
 * modules, such as the `simple` examples.
 *
 * 1. Add the module to the root that creates the Materialize instance, as
 *    in the example above. The proxies reach the console and balancerd pods
 *    inside the cluster, so the load balancers can stay internal and need no
 *    change.
 * 2. Run `terraform plan` and merge the `policy_additions` output it shows
 *    into the tailnet policy. Until the policy has those entries, the
 *    proxies can't host the services.
 * 3. Run `terraform apply`.
 * 4. Connect from a device on the tailnet:
 *    - Console: open the `console_url` output. The first request waits for
 *      the certificate and can time out; retry after a minute.
 *    - SQL: connect to the `sql_fqdn` output on port 6875.
 *
 * TLS on the SQL port is end to end between the client and balancerd, so
 * the client sees the instance's own certificate, not one from Tailscale.
 * Use `sslmode=verify-full`; `sslmode=require` doesn't verify the server
 * at all (see [Who can host the services](#who-can-host-the-services)).
 * What to verify against depends on the instance's issuer:
 *
 * - **A private CA.** Add the pgwire name to the `materialize-instance`
 *   module's `balancerd_extra_dns_names`, and pass the CA to the client:
 *
 *   ```sh
 *   psql "host=materialize-sql.tail1234.ts.net port=6875 user=<user> dbname=materialize sslmode=verify-full sslrootcert=<ca.crt>"
 *   ```
 *
 * - **A public ACME issuer**, such as the Let's Encrypt cluster issuer. It
 *   can't validate a tailnet name, and adding one would make the whole
 *   certificate fail to issue. Leave the certificate alone and have clients
 *   verify one of its existing names: libpq takes that name in `host` and
 *   the tailnet address in `hostaddr`.
 *
 * If the console signs users in through an identity provider, register the
 * console URL with it as well.
 *
 * ## BYOC
 *
 * In a BYOC stack that uses private access, Materialize provides DNS names
 * for the environment's private load balancers, with publicly trusted
 * certificates. Those names resolve to private addresses, so clients only
 * need a route to them. You run the operator in the stack's cluster from a
 * Terraform root of your own. It adds its own resources and changes none
 * that Materialize manages.
 *
 * 1. Collect the private addresses of the names clients use: the
 *    environment's console and SQL names, and the stack's two sign-in names
 *    (`ory.` and `auth.` under the stack's domain). Look each up with
 *    `dig +short <name>`.
 * 2. Make sure Terraform can reach the cluster's Kubernetes API. The stack's
 *    API server allowlist has to include the address Terraform runs from.
 * 3. Call the module with those addresses as routes:
 *
 *    ```hcl
 *    module "tailscale_operator" {
 *      source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/tailscale-operator?ref=<version>"
 *
 *      oauth_client_id = "<client ID>"
 *      oauth_audience  = "<audience>"
 *
 *      routes = [
 *        "<address of the console name>/32",
 *        "<address of the SQL name>/32",
 *        "<address of the ory. name>/32",
 *        "<address of the auth. name>/32",
 *      ]
 *
 *      # Adds a grant for these users, groups or tags to policy_additions.
 *      access_sources = ["group:data"]
 *    }
 *
 *    output "tailscale_policy_additions" {
 *      value = module.tailscale_operator.policy_additions
 *    }
 *    ```
 *
 * 4. Run `terraform plan`, merge the `policy_additions` output into the
 *    tailnet policy, and run `terraform apply`.
 * 5. On each client, accept the routes. Linux clients need
 *    `tailscale set --accept-routes`. Other platforms accept them by
 *    default.
 * 6. Connect with the names Materialize provides, as you would from inside
 *    the network. Their certificates match, so `sslmode=verify-full` works.
 *
 * Signing in to the console needs the routes to the `ory.` and `auth.`
 * addresses. Without them the console loads but sign-in doesn't complete.
 * Add any other private address clients use to `routes` the same way.
 *
 * Routes work outside BYOC too, for any environment whose names resolve to
 * private addresses. They can be combined with the service names.
 *
 * ## Who can host the services
 *
 * The tailnet policy auto-approves devices with the proxy tag as hosts of
 * the services and of any routes, and the operator creates those devices
 * for whatever the cluster asks of it. So the people who can stand in for
 * Materialize on the tailnet are the ones who can:
 *
 * - create or change an Ingress or Service that uses the `tailscale` class
 *   in the cluster, or the ProxyGroup and Connector themselves,
 * - get a token for the operator's Kubernetes service account, which is the
 *   identity Tailscale trusts.
 *
 * In practice that is anyone with admin-level access to the cluster. Keep
 * that group small, and have SQL clients verify the server's certificate,
 * so that a host that isn't Materialize can't collect passwords.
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
 *   privileged pods. GKE Autopilot and EKS Fargate don't. The operator sets
 *   this, not the chart or the module: the proxies route in the kernel, which
 *   needs a TUN device and an init container that turns on IP forwarding.
 *   The operator pod itself runs unprivileged, as a non-root user.
 * - Tailscale documents that with Cilium replacing kube-proxy, pgwire and
 *   routes to Service addresses need Cilium's socket load balancer limited to
 *   the host namespace (`socketLB.hostNamespaceOnly`). The console is not
 *   affected. Whether managed Cilium data planes are affected is not
 *   established: GKE Dataplane V2, and AKS with the Cilium data plane, which
 *   this repository's AKS module uses by default. Test pgwire and routes
 *   before relying on them there.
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

  # The chart's values for the pinned version:
  # https://github.com/tailscale/tailscale/blob/v<chart_version>/cmd/k8s-operator/deploy/chart/values.yaml
  # (for example v1.106.4). The proxies are configured with the ProxyClass
  # below instead.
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
      # The chart pulls on every start by default. The tag is pinned to the
      # chart's version, so a cached image is the same one.
      image = { pullPolicy = "IfNotPresent" }
      # The chart sets none. The operator only talks to the Kubernetes and
      # Tailscale APIs, so it runs unprivileged as a non-root user; the image
      # runs as root by default, hence a fixed one. The root filesystem stays
      # writable: the operator's own tailnet node writes its config under
      # $HOME (its state is in a Secret), and the chart can't mount a
      # volume for it.
      extraEnv = [{ name = "HOME", value = "/tmp" }]
      podSecurityContext = {
        runAsNonRoot   = true
        runAsUser      = 65532
        runAsGroup     = 65532
        seccompProfile = { type = "RuntimeDefault" }
      }
      securityContext = {
        allowPrivilegeEscalation = false
        capabilities             = { drop = ["ALL"] }
      }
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
  # chart names the service account "operator" unless nameOverride or
  # fullnameOverride is set. The module sets neither, so the subject that
  # workload identity federation matches on (the operator_subject output)
  # stays the same.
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
            {
              labels = local.proxy_pod_labels
              # The operator pulls the proxy image on every start by default.
              # Its tag is pinned to the operator's version.
              tailscaleContainer     = { imagePullPolicy = "IfNotPresent" }
              tailscaleInitContainer = { imagePullPolicy = "IfNotPresent" }
            },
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
      # Without this the operator tags the Tailscale Service with its own
      # default proxy tags, which are those of the call that installed it.
      "tailscale.com/tags" = join(",", var.proxy_tags)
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
      # As for the console: the operator's default tags are those of the call
      # that installed it.
      "tailscale.com/tags" = join(",", var.proxy_tags)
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
