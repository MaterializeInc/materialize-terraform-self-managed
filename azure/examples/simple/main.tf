provider "azurerm" {
  # Set the Azure subscription ID here or use the AZURE_SUBSCRIPTION_ID environment variable
  subscription_id = var.subscription_id

  # The monitoring storage account disables shared keys, so the provider must use
  # Azure AD for storage data-plane operations. The identity running Terraform
  # needs a data-plane role (Storage Blob Data Contributor) on it, not just a
  # control-plane role like Owner.
  storage_use_azuread = true

  # azurerm 5 registers no resource providers by default. Register the ones
  # these resources need, for subscriptions that have not used them yet.
  resource_providers_to_register = [
    "Microsoft.Compute",
    "Microsoft.ContainerService",
    "Microsoft.DBforPostgreSQL",
    "Microsoft.ManagedIdentity",
    "Microsoft.Network",
    "Microsoft.Storage",
  ]

  features {
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
    key_vault {
      purge_soft_delete_on_destroy    = true
      recover_soft_deleted_key_vaults = false
    }
  }
}

provider "kubernetes" {
  host                   = module.aks.cluster_endpoint
  client_certificate     = base64decode(module.aks.kube_config[0].client_certificate)
  client_key             = base64decode(module.aks.kube_config[0].client_key)
  cluster_ca_certificate = base64decode(module.aks.kube_config[0].cluster_ca_certificate)
}

provider "helm" {
  kubernetes {
    host                   = module.aks.cluster_endpoint
    client_certificate     = base64decode(module.aks.kube_config[0].client_certificate)
    client_key             = base64decode(module.aks.kube_config[0].client_key)
    cluster_ca_certificate = base64decode(module.aks.kube_config[0].cluster_ca_certificate)
  }
}

# lazy_load = true lets alekc/kubectl v2.4.0+ defer kubeconfig resolution
# (which is strict at provider-configure since v2.3.0) until first use. Without
# it, same-root cluster-plus-manifests applies fail at plan with an empty REST
# config because module.aks outputs are unknown before the cluster exists. See:
# https://registry.terraform.io/providers/alekc/kubectl/latest/docs#troubleshooting
provider "kubectl" {
  host                   = module.aks.cluster_endpoint
  client_certificate     = base64decode(module.aks.kube_config[0].client_certificate)
  client_key             = base64decode(module.aks.kube_config[0].client_key)
  cluster_ca_certificate = base64decode(module.aks.kube_config[0].cluster_ca_certificate)

  load_config_file = false
  lazy_load        = true
}


locals {
  vnet_config = {
    address_space                      = "10.0.0.0/16"
    aks_subnet_cidr                    = "10.0.0.0/20"
    postgres_subnet_cidr               = "10.0.16.0/24"
    enable_api_server_vnet_integration = true
    api_server_subnet_cidr             = "10.0.32.0/27" # keeping atleast 32 IPs reserved for API server and related services used in delegation might reduce it later.
  }

  aks_config = {
    kubernetes_version         = "1.35"
    service_cidr               = "10.1.0.0/16"
    enable_azure_monitor       = false
    log_analytics_workspace_id = null
  }

  materialize_vm_sizes = ["Standard_E4pds_v6"]
  generic_vm_sizes     = ["Standard_D4ps_v6"]

  database_config = {
    sku_name         = "GP_Standard_D2ds_v5"
    postgres_version = "18"
    storage_mb       = 32768
    # Premium SSD v2 at its free baseline, for new deployments. If this root
    # already has a server on Premium SSD, changing its storage type replaces it
    # and destroys the metadata: set Premium_LRS (and null IOPS and throughput)
    # here, or migrate with scripts/azure-migrate-metadata-premium-ssd-v2.md.
    storage_type                  = "PremiumV2_LRS"
    storage_iops                  = 3000
    storage_throughput            = 125
    backup_retention_days         = 7
    administrator_login           = "materialize"
    administrator_password        = null # Will generate random password
    database_name                 = "materialize"
    public_network_access_enabled = false
  }

  storage_container_name = "materialize"

  database_statement_timeout = "15min"

  metadata_backend_url = format(
    "postgres://%s:%s@%s/%s?sslmode=require&options=-c%%20statement_timeout%%3D%s",
    module.database.administrator_login,
    urlencode(module.database.administrator_password),
    module.database.server_fqdn,
    local.database_config.database_name,
    local.database_statement_timeout
  )

  persist_backend_url = format(
    "%s%s",
    module.storage.primary_blob_endpoint,
    module.storage.container_name,
  )

  materialize_instance_namespace = "materialize-environment"
  # Named here rather than left to each module's default, and passed to the
  # operator, monitoring_crds and monitoring modules, so they cannot drift apart:
  # the operator and monitoring_crds create these namespaces and monitoring
  # scopes its scrape targets to them.
  materialize_operator_namespace = "materialize"
  monitoring_namespace           = "monitoring"
  materialize_instance_name      = "main"

  # Common node scheduling configuration
  generic_node_labels = {
    "workload" = "generic"
  }

  materialize_node_labels = {
    "workload" = "materialize-instance"
  }

  # Hostnames under var.dns's stem domain, unless var.dns.subdomains names
  # others. "@" is the stem itself.
  dns_subdomains = merge({
    console   = "@"
    balancerd = "balancerd"
    grafana   = "grafana"
  }, try(var.dns.subdomains, {}))

  letsencrypt = try(var.dns.letsencrypt, null) != null

  # cert-manager ClusterIssuer for the browser-facing certificates, the
  # console's, balancerd's and Grafana's: Let's Encrypt with var.dns.letsencrypt,
  # and the built-in self-signed issuer otherwise. That issuer signs from a CA,
  # which cert-manager writes into each certificate Secret's ca.crt, so the
  # monitoring stack's scrape of Grafana trusts it from there.
  cert_issuer = local.letsencrypt ? {
    name = module.letsencrypt_cluster_issuer[0].issuer_name
    kind = "ClusterIssuer"
    } : {
    name = module.self_signed_cluster_issuer.issuer_name
    kind = "ClusterIssuer"
  }
  cert_issuer_ca = local.letsencrypt ? "public" : "secret"
  grafana_host   = var.dns != null ? module.dns[0].fqdns.grafana : var.grafana_host

  materialize_node_taints = [
    {
      key    = "materialize.cloud/workload"
      value  = "materialize-instance"
      effect = "NoSchedule"
    }
  ]

  materialize_tolerations = [
    {
      key      = "materialize.cloud/workload"
      value    = "materialize-instance"
      operator = "Equal"
      effect   = "NoSchedule"
    }
  ]

  # https://learn.microsoft.com/en-us/azure/aks/concepts-storage#storage-classes
  storage_class = "managed-csi"

}


resource "azurerm_resource_group" "materialize" {
  name     = var.resource_group_name
  location = var.location
}


module "networking" {
  source = "../../modules/networking"

  resource_group_name                = azurerm_resource_group.materialize.name
  location                           = var.location
  prefix                             = var.name_prefix
  vnet_address_space                 = local.vnet_config.address_space
  aks_subnet_cidr                    = local.vnet_config.aks_subnet_cidr
  postgres_subnet_cidr               = local.vnet_config.postgres_subnet_cidr
  enable_api_server_vnet_integration = local.vnet_config.enable_api_server_vnet_integration
  api_server_subnet_cidr             = local.vnet_config.api_server_subnet_cidr

  tags = var.tags

  depends_on = [azurerm_resource_group.materialize]
}

# AKS Cluster with a fixed-size default node pool. Node Auto Provisioning adds
# the rest of the nodes from the NodePools below.
module "aks" {
  source = "../../modules/aks"

  resource_group_name = azurerm_resource_group.materialize.name
  kubernetes_version  = local.aks_config.kubernetes_version
  service_cidr        = local.aks_config.service_cidr
  location            = var.location
  prefix              = var.name_prefix
  vnet_name           = module.networking.vnet_name
  subnet_name         = module.networking.aks_subnet_name
  subnet_id           = module.networking.aks_subnet_id

  enable_api_server_vnet_integration = local.vnet_config.enable_api_server_vnet_integration
  k8s_apiserver_authorized_networks  = concat(coalesce(var.k8s_apiserver_authorized_networks, []), ["${module.networking.nat_gateway_public_ip}/32"])
  api_server_subnet_id               = module.networking.api_server_subnet_id

  # Default node pool (runs all workloads except Materialize). It can't
  # autoscale under Node Auto Provisioning; nodepool_generic takes the overflow.
  default_node_pool_vm_size     = "Standard_D4ps_v6"
  default_node_pool_node_count  = 2
  default_node_pool_node_labels = local.generic_node_labels

  # Optional: Enable monitoring
  enable_azure_monitor       = local.aks_config.enable_azure_monitor
  log_analytics_workspace_id = local.aks_config.log_analytics_workspace_id

  tags = var.tags

  depends_on = [azurerm_resource_group.materialize]
}

# Install the monitoring namespace and CRDs before anything that ships a
# ServiceMonitor. A chart that declares one before the CRDs exist either fails
# its install or quietly leaves the monitor out for good. Each component below
# turns its monitor on from `crds_installed`, which also makes it wait for the
# CRDs. Without the monitoring stack this still creates the namespace, as the
# operator module used to.
module "monitoring_crds" {
  source = "../../../kubernetes/modules/monitoring-crds"

  namespace    = local.monitoring_namespace
  install_crds = var.enable_observability

  depends_on = [module.aks]
}

# State migration: the operator module used to create the namespace, and the
# monitoring module used to install the CRDs. Both move here as they are, so
# neither is recreated. The namespace's block matters most: without it,
# Terraform destroys the monitoring namespace and everything in it.
moved {
  from = module.operator.kubernetes_namespace.monitoring[0]
  to   = module.monitoring_crds.kubernetes_namespace.monitoring[0]
}

moved {
  from = module.monitoring[0].module.monitoring.helm_release.crds[0]
  to   = module.monitoring_crds.helm_release.crds[0]
}

# Node Auto Provisioning NodePool for generic workloads that don't fit on the
# default node pool.
module "nodepool_generic" {
  source = "../../modules/nap-nodepool"

  name        = "generic"
  location    = var.location
  vm_sizes    = local.generic_vm_sizes
  node_labels = local.generic_node_labels
  tags        = var.tags

  expire_after = "168h"
  # Generic workloads can tolerate eviction, so cap how long draining
  # pods can delay node replacement.
  termination_grace_period = "300s"

  depends_on = [module.aks]
}

# Node Auto Provisioning NodePool dedicated to Materialize, with swap on the
# local NVMe disks.
module "nodepool_materialize" {
  source = "../../modules/nap-nodepool"

  name         = "materialize"
  location     = var.location
  vm_sizes     = local.materialize_vm_sizes
  swap_enabled = true
  node_labels  = local.materialize_node_labels
  node_taints  = local.materialize_node_taints
  tags         = var.tags

  # WARNING: leave expire_after at "Never" and termination_grace_period unset.
  # Otherwise Karpenter removes nodes even though Materialize pods carry the
  # karpenter.sh/do-not-disrupt annotation. Roll nodes gracefully instead:
  # cordon them, then roll out every Materialize instance on them.

  depends_on = [module.aks]
}


module "database" {
  source = "../../modules/database"

  depends_on = [module.networking]

  # Database configuration using new structure
  databases = [
    {
      name      = local.database_config.database_name
      charset   = "UTF8"
      collation = "en_US.utf8"
    }
  ]

  # Administrator configuration
  administrator_login = local.database_config.administrator_login

  # Infrastructure configuration
  resource_group_name = azurerm_resource_group.materialize.name
  location            = var.location
  prefix              = var.name_prefix
  subnet_id           = module.networking.postgres_subnet_id
  private_dns_zone_id = module.networking.private_dns_zone_id

  # Database server configuration
  sku_name                      = local.database_config.sku_name
  postgres_version              = local.database_config.postgres_version
  storage_mb                    = local.database_config.storage_mb
  storage_type                  = local.database_config.storage_type
  storage_iops                  = local.database_config.storage_iops
  storage_throughput            = local.database_config.storage_throughput
  backup_retention_days         = local.database_config.backup_retention_days
  public_network_access_enabled = local.database_config.public_network_access_enabled

  tags = var.tags
}

module "storage" {
  source = "../../modules/storage"

  resource_group_name            = azurerm_resource_group.materialize.name
  location                       = var.location
  prefix                         = var.name_prefix
  workload_identity_principal_id = module.aks.workload_identity_principal_id
  subnets                        = [module.networking.aks_subnet_id]
  container_name                 = local.storage_container_name
  versioning                     = false
  # Shorter than the module default of 30 days, so that deleted blobs are not
  # kept in soft delete for a month.
  version_ttl = 7

  # Workload identity federation configuration
  workload_identity_id      = module.aks.workload_identity_id
  oidc_issuer_url           = module.aks.cluster_oidc_issuer_url
  service_account_namespace = local.materialize_instance_namespace
  service_account_name      = local.materialize_instance_name

  storage_account_tags = var.tags

  depends_on = [azurerm_resource_group.materialize]
}

resource "random_password" "external_login_password_mz_system" {
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# Deploy custom CoreDNS with TTL 0 (AKS's coredns doesn't support disabling caching)
module "coredns" {
  source             = "../../../kubernetes/modules/coredns"
  node_selector      = local.generic_node_labels
  kubeconfig_data    = module.aks.kube_config_raw
  cluster_identifier = module.aks.cluster_name
  depends_on = [
    module.aks,
    module.networking,
    module.nodepool_generic,
  ]
}

module "cert_manager" {
  source = "../../../kubernetes/modules/cert-manager"

  enable_service_monitor = module.monitoring_crds.crds_installed

  node_selector = local.generic_node_labels

  # The identity cert-manager answers DNS-01 challenges with, for the Let's
  # Encrypt issuer when var.dns.letsencrypt is set.
  service_account_annotations = local.letsencrypt ? module.dns[0].cert_manager_service_account_annotations : {}
  pod_labels                  = local.letsencrypt ? module.dns[0].cert_manager_pod_labels : {}

  depends_on = [
    module.aks,
    module.networking,
    module.coredns,
    module.nodepool_generic,
  ]
}

module "self_signed_cluster_issuer" {
  source = "../../../kubernetes/modules/self-signed-cluster-issuer"

  name_prefix = var.name_prefix

  depends_on = [
    module.cert_manager,
  ]
}

# Publicly trusted certificates for the console and balancerd hostnames, when
# var.dns.letsencrypt is set. It answers DNS-01 challenges in var.dns's zone.
module "letsencrypt_cluster_issuer" {
  count  = local.letsencrypt ? 1 : 0
  source = "../../../kubernetes/modules/cert-manager/letsencrypt-cluster-issuer"

  name_prefix      = var.name_prefix
  acme_email       = var.dns.letsencrypt.acme_email
  acme_server_prod = var.dns.letsencrypt.acme_server_prod
  solvers          = [module.dns[0].acme_dns01_solver]

  depends_on = [
    module.cert_manager,
  ]
}

module "operator" {
  source = "../../modules/operator"

  # module.monitoring_crds creates the monitoring namespace.
  create_monitoring_namespace = false

  operator_version = var.materialize_version

  name_prefix = var.name_prefix
  location    = var.location

  instance_pod_tolerations = local.materialize_tolerations
  instance_node_selector   = local.materialize_node_labels

  # node selector for operator and metrics-server workloads
  operator_node_selector = local.generic_node_labels

  # The operator creates its namespace; monitoring_crds creates the monitoring one.
  operator_namespace   = local.materialize_operator_namespace
  monitoring_namespace = module.monitoring_crds.namespace

  # Enable Prometheus scrape annotations when observability is enabled
  helm_values = var.enable_observability ? {
    observability = {
      enabled = true
      prometheus = {
        scrapeAnnotations = {
          enabled = true
        }
      }
    }
  } : {}
  enable_network_policies = true
  depends_on = [
    module.aks,
    module.database,
    module.storage,
    module.coredns,
    module.cert_manager,
    module.nodepool_generic,
  ]
}

module "monitoring" {
  count  = var.enable_observability ? 1 : 0
  source = "../../modules/monitoring"

  prefix              = var.name_prefix
  resource_group_name = azurerm_resource_group.materialize.name
  location            = var.location

  namespace = module.monitoring_crds.namespace
  # module.monitoring_crds creates the namespace and installs the CRDs, ahead of
  # the components whose ServiceMonitors need them.
  create_namespace       = false
  enable_monitoring_crds = false

  cluster_name    = module.aks.cluster_name
  oidc_issuer_url = module.aks.cluster_oidc_issuer_url

  node_selector = local.generic_node_labels
  storage_class = local.storage_class

  # The AKS node pools here aren't pinned to zones (the aks module's
  # `availability_zones` and the NodePools' `zones` are left at their null
  # defaults), so the chart's hard zone spread on Thanos Receive and Loki's
  # ingesters can have a single domain to place into. Below its floor of two zones
  # those pods stay Pending forever rather than merely unbalanced, so relax
  # `minDomains` to 1. Raise this to the real count, and it becomes real
  # protection, if you give the node pools zones.
  min_zones = 1

  # The gateway's secret filter, which replaces each credential it finds in a
  # log line with `<redacted:RULE_ID>` before the line is stored. Off unless set
  # here, because it scans every log line the gateway handles. `shadow` costs
  # the same scan and leaves every line as it was, adding a redacted copy of
  # each line `on` would have changed, labeled `secretfilter="shadow"`. Run it
  # first to see what the filter catches in your logs.
  #
  # secret_filter = "shadow"

  # Datadog and generic OTLP (Honeycomb, Grafana Cloud, your own collector) fan
  # out the same way, and need no cloud resources — so they are set here rather
  # than behind an `enable_*` toggle. Commented out because both need a
  # credential; the module puts it in a Secret rather than the Helm values, and
  # rolls the gateway when it changes.
  #
  # Declare the two credentials as `sensitive` variables of your own before
  # uncommenting — this example does not, and they belong in `terraform.tfvars`
  # or `TF_VAR_*` rather than as literals in a file you commit.
  #
  # datadog_metrics = { site = "datadoghq.com" }
  # datadog_api_key = var.datadog_api_key
  #
  # otlp_metrics = {
  #   url          = "api.honeycomb.io"
  #   auth_headers = { "x-honeycomb-dataset" = "mzmon" }
  # }
  # otlp_auth_header_secrets = { "x-honeycomb-team" = var.honeycomb_api_key }

  # Where alerts go. A default install configures no receiver, so every alert
  # reaches nobody until one is set. Commented out for the same reason as the
  # destinations above: receivers need credentials. A receiver references each
  # one by path, and `alerting_receiver_secrets` supplies it as a Secret rather
  # than as Helm values. Declare those as `sensitive` variables of your own too.
  #
  # alerting = {
  #   preset = "critical-infrastructure"
  #   receivers = {
  #     oncall = {
  #       class  = "page"
  #       config = { pagerduty_configs = [{ routing_key_file = "/etc/alertmanager/secrets/alertmanager-receivers/pagerduty-key" }] }
  #     }
  #     platform = {
  #       class  = ["high", "normal"]
  #       config = { slack_configs = [{ channel = "#platform-alerts", api_url_file = "/etc/alertmanager/secrets/alertmanager-receivers/slack-url" }] }
  #     }
  #   }
  # }
  # alerting_receiver_secrets = {
  #   "pagerduty-key" = var.pagerduty_routing_key
  #   "slack-url"     = var.platform_slack_webhook
  # }

  materialize_instance_namespace = local.materialize_instance_namespace
  materialize_operator_namespace = local.materialize_operator_namespace

  # The metadata database, which the postgres-exporter watches as `consensus`
  # beside Grafana's, and whose provider metrics the recording rules read when
  # the provider pull is on. The exporter connects as the user Materialize does;
  # see `enable_postgres_exporter` for a role that can only read statistics.
  metadata_database = {
    resource_id = module.database.server_name
    host        = module.database.server_fqdn
    database    = local.database_config.database_name
    user        = module.database.administrator_login
  }
  metadata_database_password = module.database.administrator_password

  # Azure Monitor's view of the dependencies Materialize cannot run without —
  # the metadata database's CPU, memory, storage, connections, disk throttling
  # and transaction-ID use, and the persist account's size, availability and
  # latency. The module adds its own storage account and Grafana's database.
  # Those are named here rather than discovered.
  #
  # The cluster's autoscaler is read from the cluster, and its node VMs from the
  # scale sets in its node resource group, which AKS creates and replaces, so
  # the pull finds them there. The gateway's identity can read only these
  # resources and that group, so nothing else in the subscription is pulled.
  #
  # The cluster's load balancers are in the same group: AKS puts every
  # LoadBalancer Service, Materialize's and Grafana's, behind them. The NAT
  # gateway is the nodes' way out of the virtual network, so its port
  # exhaustion is why a Materialize source can stall with no cause in the
  # cluster.
  provider_metrics = var.enable_provider_metrics ? {
    postgres_server_ids = [module.database.server_id]
    storage_account_ids = [module.storage.storage_account_id]
    aks_clusters = [{
      id                  = module.aks.cluster_id
      node_resource_group = module.aks.cluster_node_resource_group
    }]
    load_balancer_clusters = [{
      id                  = module.aks.cluster_id
      node_resource_group = module.aks.cluster_node_resource_group
    }]
    nat_gateway_ids = [module.networking.nat_gateway_id]
  } : null

  # A dedicated Flexible Server for Grafana's own state, so dashboards and API
  # tokens created in the UI survive a pod restart. Separate from
  # `module.database` because a Flexible Server has one administrator login and no
  # ARM resource for additional roles.
  grafana_database = {
    subnet_id           = module.networking.postgres_subnet_id
    private_dns_zone_id = module.networking.private_dns_zone_id
  }

  # Off by default: the monitoring module refuses a public Grafana with an
  # unrestricted allowlist, and this is the acknowledgement that lifts it.
  # See `grafana_allow_public_access`.
  additional_values = var.grafana_allow_public_access ? [
    yamlencode({ connections = { grafana = { allowPublicAccess = true } } })
  ] : []

  # Always passed, following the same two root variables the Materialize console
  # and balancerd load balancers already use. Internal by default; `host` is
  # optional because an Azure/GCP load balancer answers on an IP, and setting it
  # is what lets `root_url` be correct.
  grafana_load_balancer = {
    internal            = var.internal_load_balancer
    ingress_cidr_blocks = local.ingress_cidrs.grafana
    host                = local.grafana_host
  }

  tags = var.tags

  # Certificates are on by default and no internal issuer is named here, so the chart
  # bootstraps a self-signed root scoped to the monitoring release. That is
  # deliberate, and the reason this differs from `module.materialize_instance`
  # above: none of the components behind Grafana implements per-client
  # authorization, so "signed by the CA we trust" is the whole authorization
  # decision, and handing them the cluster's general-purpose issuer would reduce
  # that to "has any certificate". Set `internal_issuer_ref` to share one
  # knowingly.
  #
  # `issuer_ref` is the *browser-facing* issuer, the console's, and issues only
  # alongside `grafana_external_dns_names`. Whenever Grafana has a hostname, that
  # issuer signs a certificate for it and Grafana serves HTTPS on port 443.
  # `issuer_ca` says how the monitoring stack's own scrape of Grafana trusts the
  # certificate.
  issuer_ref                 = local.grafana_host != null ? local.cert_issuer : null
  issuer_ca                  = local.cert_issuer_ca
  grafana_external_dns_names = local.grafana_host != null ? [local.grafana_host] : []

  depends_on = [
    # cert-manager, because the monitoring stack issues Certificates by default
    # and its CRDs have to exist before the Helm release renders them. Without
    # this the two race, and the loser fails the apply on an unknown
    # `cert-manager.io/v1` kind rather than waiting.
    module.cert_manager,
    module.operator,
    module.aks,
    module.coredns,
    module.nodepool_generic,
  ]
}

module "materialize_instance" {
  source                  = "../../../kubernetes/modules/materialize-instance"
  environmentd_version    = var.materialize_version
  instance_name           = local.materialize_instance_name
  instance_namespace      = local.materialize_instance_namespace
  metadata_backend_url    = local.metadata_backend_url
  persist_backend_url     = local.persist_backend_url
  enable_network_policies = true

  # Rollout configuration
  force_rollout   = var.force_rollout
  request_rollout = var.request_rollout

  # The password for the external login to the Materialize instance
  authenticator_kind                = "Password"
  external_login_password_mz_system = random_password.external_login_password_mz_system.result

  # Azure workload identity annotations for service account
  service_account_annotations = {
    "azure.workload.identity/client-id" = module.aks.workload_identity_client_id
  }
  pod_labels = {
    "azure.workload.identity/use" = "true"
  }

  license_key = var.license_key

  # With var.dns.letsencrypt, Let's Encrypt signs the browser-facing console and
  # balancerd certificates, and the self-signed issuer keeps the internal ones,
  # whose cluster.local names a public CA cannot sign.
  issuer_ref = local.cert_issuer
  internal_issuer_ref = local.letsencrypt ? {
    name = module.self_signed_cluster_issuer.issuer_name
    kind = "ClusterIssuer"
  } : null

  console_extra_dns_names   = var.dns != null ? [module.dns[0].fqdns.console] : []
  balancerd_extra_dns_names = var.dns != null ? [module.dns[0].fqdns.balancerd] : []

  # System parameters for the Materialize instance
  # See: https://materialize.com/docs/self-managed-deployments/configuration-system-parameters/
  # Example settings:
  #   max_connections               = "1000"
  #   allowed_cluster_replica_sizes = "'25cc', '50cc', '100cc', '200cc', '400cc', '800cc', '1600cc', '3200cc'"
  #   max_clusters                  = "10"
  #   max_sources                   = "50"
  #   max_sinks                     = "50"
  system_parameters = {}

  depends_on = [
    module.aks,
    module.database,
    module.storage,
    module.networking,
    module.self_signed_cluster_issuer,
    module.operator,
    module.nodepool_materialize,
    module.coredns,
  ]
}

# Allowlist per group of load balancers: var.ingress_cidr_blocks_by_service where
# set, var.ingress_cidr_blocks otherwise.
locals {
  ingress_cidrs = {
    for service in ["console", "balancerd", "grafana"] :
    service => coalesce(var.ingress_cidr_blocks_by_service[service], var.ingress_cidr_blocks)
  }
}

module "load_balancers" {
  source = "../../modules/load_balancers"

  instance_name                 = local.materialize_instance_name
  namespace                     = local.materialize_instance_namespace
  resource_id                   = module.materialize_instance.instance_resource_id
  internal                      = var.internal_load_balancer
  ingress_cidr_blocks           = var.internal_load_balancer ? null : var.ingress_cidr_blocks
  console_ingress_cidr_blocks   = local.ingress_cidrs.console
  balancerd_ingress_cidr_blocks = local.ingress_cidrs.balancerd

  depends_on = [
    module.materialize_instance,
  ]
}

# Records for the console and balancerd hostnames in an existing Azure DNS zone,
# and cert-manager's DNS-01 identity when var.dns.letsencrypt is set. Only
# names go into subdomains; the load balancer addresses go into records, so the
# names can feed the instance these load balancers front without a cycle.
module "dns" {
  count  = var.dns != null ? 1 : 0
  source = "../../modules/dns"

  prefix                   = var.name_prefix
  zone_name                = var.dns.zone_name
  zone_resource_group_name = var.dns.zone_resource_group_name
  stem_domain              = var.dns.stem_domain
  tags                     = var.tags

  subdomains = {
    console   = { subdomain = local.dns_subdomains.console }
    balancerd = { subdomain = local.dns_subdomains.balancerd }
    # Its address is the one the monitoring module reads back from Grafana's
    # Service, which the Helm release waits on.
    grafana = { subdomain = local.dns_subdomains.grafana, create = var.enable_observability }
  }
  records = merge(
    {
      console   = [module.load_balancers.console_load_balancer_ip]
      balancerd = [module.load_balancers.balancerd_load_balancer_ip]
    },
    var.enable_observability ? { grafana = compact([module.monitoring[0].grafana_load_balancer_address]) } : {},
  )

  cert_manager_dns01 = local.letsencrypt ? {
    oidc_issuer_url     = module.aks.cluster_oidc_issuer_url
    resource_group_name = azurerm_resource_group.materialize.name
    location            = var.location
  } : null
}
