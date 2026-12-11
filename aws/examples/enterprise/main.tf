provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile

  default_tags {
    tags = var.tags
  }
}

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region, "--profile", var.aws_profile]
  }
}

provider "helm" {
  kubernetes {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

    exec {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region, "--profile", var.aws_profile]
    }
  }
}

provider "kubectl" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region, "--profile", var.aws_profile]
  }

  load_config_file = false
  lazy_load        = true
}

# 1. Create network infrastructure
module "networking" {
  source      = "../../modules/networking"
  name_prefix = var.name_prefix

  vpc_cidr             = "10.0.0.0/16"
  availability_zones   = ["us-east-1a", "us-east-1b", "us-east-1c"]
  private_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
  public_subnet_cidrs  = ["10.0.101.0/24", "10.0.102.0/24", "10.0.103.0/24"]

  enable_vpc_endpoints = true

  tags = var.tags
}

# 2. Create EKS cluster
module "eks" {
  source                                   = "../../modules/eks"
  name_prefix                              = var.name_prefix
  cluster_version                          = "1.35"
  vpc_id                                   = module.networking.vpc_id
  private_subnet_ids                       = module.networking.private_subnet_ids
  cluster_enabled_log_types                = ["api", "audit"]
  enable_cluster_creator_admin_permissions = true
  materialize_node_ingress_cidrs           = [module.networking.vpc_cidr_block]
  k8s_apiserver_authorized_networks        = var.k8s_apiserver_authorized_networks
  tags                                     = var.tags
}

# 2.0 Install the monitoring namespace and CRDs before anything that ships a
# ServiceMonitor. A chart that declares one before the CRDs exist either fails
# its install or quietly leaves the monitor out for good. Each component below
# turns its monitor on from `crds_installed`, which also makes it wait for the
# CRDs. Without the monitoring stack this still creates the namespace, as the
# operator module used to.
module "monitoring_crds" {
  source = "../../../kubernetes/modules/monitoring-crds"

  namespace    = local.monitoring_namespace
  install_crds = var.enable_observability

  depends_on = [module.eks]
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

# 2.1 Install VPC CNI with Network Policy support.
# Must be installed before any node group: clusters created with EKS module
# v21+ no longer bootstrap a default CNI, and nodes cannot become Ready
# without one.
module "vpc_cni" {
  source = "../../modules/vpc-cni"

  name_prefix       = var.name_prefix
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_issuer_url   = module.eks.cluster_oidc_issuer_url
  kubeconfig_data   = local.kubeconfig_data

  enable_network_policy    = true
  enable_policy_event_logs = true

  tags = var.tags

  depends_on = [module.eks]
}

# 2.1.1 Create base node group for Karpenter and coredns
module "base_node_group" {
  source = "../../modules/eks-node-group"

  cluster_name                      = module.eks.cluster_name
  subnet_ids                        = module.networking.private_subnet_ids
  node_group_name                   = "${var.name_prefix}-base"
  instance_types                    = local.instance_types_base
  swap_enabled                      = false
  min_size                          = 2
  max_size                          = 3
  desired_size                      = 2
  labels                            = local.base_node_labels
  cluster_service_cidr              = module.eks.cluster_service_cidr
  cluster_primary_security_group_id = module.eks.node_security_group_id
  aws_region                        = var.aws_region
  aws_profile                       = var.aws_profile
  # Resolved at the root so they are known at plan time; a module-level
  # depends_on defers data sources inside the module (see the eks-node-group
  # partition variable description).
  partition  = data.aws_partition.current.partition
  account_id = data.aws_caller_identity.current.account_id
  tags       = var.tags

  depends_on = [module.vpc_cni]
}

module "coredns" {
  source = "../../../kubernetes/modules/coredns"

  node_selector = local.base_node_labels
  # in aws coredns autoscaler deployment doesn't exist
  disable_default_coredns_autoscaler = false
  # Clusters created with EKS module v21+ no longer bootstrap the default
  # CoreDNS, so the service account and kube-dns Service must be managed
  # here. Clusters created with v20 and earlier already have a bootstrapped
  # kube-dns Service, which must be imported into state before applying:
  #   terraform import 'module.coredns.kubernetes_service.kube_dns[0]' kube-system/kube-dns
  create_coredns_service_account = true
  create_kube_dns_service        = true
  kube_dns_service_cluster_ip    = cidrhost(module.eks.cluster_service_cidr, 10)
  kubeconfig_data                = local.kubeconfig_data
  cluster_identifier             = module.eks.cluster_name
  # Resolve the Polis FQDN to its internal service in-cluster (hairpin fix).
  # Built here, not from module.ory, to avoid a cycle: ory depends_on coredns.
  extra_rewrites = var.enable_polis ? [{
    from = local.hostnames.polis
    to   = "polis-internal.${local.ory_namespace}.svc.cluster.local"
  }] : []

  depends_on = [
    module.base_node_group,
    module.vpc_cni,
  ]
}

# Install node-local-dns to cache DNS lookups on every node
module "node_local_dns" {
  source = "../../../kubernetes/modules/node-local-dns"

  enable_service_monitor = module.monitoring_crds.crds_installed

  # EKS assigns kube-dns the .10 address of the cluster service CIDR
  dns_server = cidrhost(module.eks.cluster_service_cidr, 10)

  depends_on = [
    module.base_node_group,
    module.coredns,
  ]
}

# 2.2 Install Karpenter to manage creation of additional nodes
module "karpenter" {
  source = "../../modules/karpenter"

  enable_service_monitor = module.monitoring_crds.crds_installed
  # The node pools' instance types, for Karpenter's capacity-availability metric.
  service_monitor_instance_types = distinct(concat(local.instance_types_generic, local.instance_types_materialize))

  name_prefix             = var.name_prefix
  cluster_name            = module.eks.cluster_name
  cluster_endpoint        = module.eks.cluster_endpoint
  oidc_provider_arn       = module.eks.oidc_provider_arn
  cluster_oidc_issuer_url = module.eks.cluster_oidc_issuer_url
  node_selector           = local.base_node_labels

  depends_on = [module.base_node_group]
}

# Create a generic nodeclass and nodepool for all workloads except Materialize.
module "ec2nodeclass_generic" {
  source = "../../modules/karpenter-ec2nodeclass"

  name               = local.nodeclass_name_generic
  ami_selector_terms = local.ami_selector_terms
  instance_types     = local.instance_types_generic
  instance_profile   = module.karpenter.node_instance_profile
  security_group_ids = [module.eks.node_security_group_id]
  subnet_ids         = module.networking.private_subnet_ids
  swap_enabled       = false
  tags               = var.tags

  # Wait for the Karpenter helm release that installs the EC2NodeClass CRD.
  depends_on = [module.karpenter]
}

module "nodepool_generic" {
  source = "../../modules/karpenter-nodepool"

  name           = local.nodeclass_name_generic
  nodeclass_name = local.nodeclass_name_generic
  instance_types = local.instance_types_generic
  node_labels    = local.generic_node_labels
  expire_after   = "168h"

  # Generic workloads can tolerate eviction, so cap how long draining
  # pods can delay node replacement.
  termination_grace_period = "300s"

  kubeconfig_data = local.kubeconfig_data

  depends_on = [
    module.ec2nodeclass_generic,
    module.coredns,
  ]
}

# Create a dedicated nodeclass and nodepool for Materialize pods.
module "ec2nodeclass_materialize" {
  source = "../../modules/karpenter-ec2nodeclass"

  name               = local.nodeclass_name_materialize
  ami_selector_terms = local.ami_selector_terms
  instance_types     = local.instance_types_materialize
  instance_profile   = module.karpenter.node_instance_profile
  security_group_ids = [module.eks.node_security_group_id]
  subnet_ids         = module.networking.private_subnet_ids
  swap_enabled       = true
  tags               = var.tags

  # See note on ec2nodeclass_generic.
  depends_on = [module.karpenter]
}

module "nodepool_materialize" {
  source = "../../modules/karpenter-nodepool"

  name           = local.nodeclass_name_materialize
  nodeclass_name = local.nodeclass_name_materialize
  instance_types = local.instance_types_materialize
  node_labels    = local.materialize_node_labels
  node_taints    = local.materialize_node_taints
  # WARNING: setting this to any value other than Never may cause
  # downtime. Karpenter will remove nodes regardless of whether they
  # have pods with do-not-disrupt labels. If you set this to any duration
  # you should ensure that you always gracefully roll nodes during a
  # materialize rollout. To do this cordon the node, perform an upgrade or
  # forced rollout of all materialize instances that may be using the node pool.
  # the node should have all pods removed from it and be consolidated. You may
  # also delete the node after all clusterd and environmentd pods have been moved off.
  expire_after = "Never"

  # WARNING: leave termination_grace_period unset here. If set, Karpenter
  # will replace drifted nodes (e.g. after an instance type change) even
  # though Materialize pods carry the karpenter.sh/do-not-disrupt
  # annotation, force-evicting them once the deadline passes. Unset, those
  # pods block disruption until a Materialize rollout moves them.

  kubeconfig_data = local.kubeconfig_data

  depends_on = [
    module.ec2nodeclass_materialize,
    module.coredns,
  ]
}

# 3. Install AWS Load Balancer Controller
module "aws_lbc" {
  source = "../../modules/aws-lbc"

  enable_service_monitor = module.monitoring_crds.crds_installed

  name_prefix       = var.name_prefix
  eks_cluster_name  = module.eks.cluster_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_issuer_url   = module.eks.cluster_oidc_issuer_url
  vpc_id            = module.networking.vpc_id
  region            = var.aws_region
  node_selector     = local.generic_node_labels

  tags = var.tags

  depends_on = [
    module.nodepool_generic,
    module.coredns,
  ]
}

# 4. Install EBS CSI Driver for dynamic EBS volume provisioning
module "ebs_csi_driver" {
  source = "../../modules/ebs-csi-driver"

  enable_service_monitor = module.monitoring_crds.crds_installed

  name_prefix       = var.name_prefix
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_issuer_url   = module.eks.cluster_oidc_issuer_url
  node_selector     = local.generic_node_labels

  # Lets destroy wait for the driver to release its volumes before it is
  # uninstalled. See the module's volume_drain.
  kubeconfig_data = local.kubeconfig_data

  tags = var.tags

  depends_on = [
    module.base_node_group,
    module.coredns,
    # The chart creates metrics Services, which the LBC's Service webhook must
    # admit. Installed in parallel, the webhook is registered before its pod is
    # ready, and the install fails with "no endpoints available".
    module.aws_lbc,
    # The controller runs on this pool, and destroy's volume drain needs it
    # to detach volumes. Without this, destroy can remove the pool's nodes
    # during the drain, leaving the controller Pending and the drain timing out.
    module.nodepool_generic,
  ]
}

# 5. Install Certificate Manager for TLS
module "cert_manager" {
  source = "../../../kubernetes/modules/cert-manager"

  enable_service_monitor = module.monitoring_crds.crds_installed

  node_selector = local.generic_node_labels

  # The identity cert-manager answers DNS-01 challenges with, for the Let's
  # Encrypt issuer when var.dns.letsencrypt is set.
  service_account_annotations = local.letsencrypt ? module.dns[0].cert_manager_service_account_annotations : {}
  pod_labels                  = local.letsencrypt ? module.dns[0].cert_manager_pod_labels : {}

  # Wait for the AWS LBC; its MutatingWebhookConfiguration intercepts every
  # Service create, so anything creating a Service first fails the webhook.
  depends_on = [
    module.eks,
    module.nodepool_generic,
    module.coredns,
    module.aws_lbc,
  ]
}

# Self-signed ClusterIssuer for the internal mTLS cert (*.cluster.local SANs,
# which public ACME issuers reject) and the browser-facing cert fallback.
module "self_signed_cluster_issuer" {
  source = "../../../kubernetes/modules/self-signed-cluster-issuer"

  name_prefix = var.name_prefix

  depends_on = [
    module.cert_manager,
  ]
}

# Publicly trusted certificates for the browser-facing hostnames, when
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

# 6. Install Materialize Operator
module "operator" {
  source = "../../modules/operator"

  # module.monitoring_crds creates the monitoring namespace.
  create_monitoring_namespace           = false
  enable_metrics_server_service_monitor = module.monitoring_crds.crds_installed

  operator_version = var.materialize_version

  name_prefix    = var.name_prefix
  aws_region     = var.aws_region
  aws_account_id = data.aws_caller_identity.current.account_id

  # tolerations and node selector for all mz instance workloads on AWS
  instance_pod_tolerations = local.materialize_tolerations
  instance_node_selector   = local.materialize_node_labels

  # node selector for operator and metrics-server workloads
  operator_node_selector = local.generic_node_labels

  enable_network_policies = true
  operator_namespace      = local.operator_namespace
  monitoring_namespace    = module.monitoring_crds.namespace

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

  depends_on = [
    module.nodepool_generic,
    module.coredns,
    module.vpc_cni,
    module.cert_manager,
  ]
}

resource "random_password" "database_password" {
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "random_password" "external_login_password_mz_system" {
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# One password per Ory database instance, so a leaked DSN only opens its own.
# Kratos keeps the password the shared one had.
moved {
  from = random_password.ory_database_password
  to   = random_password.ory_kratos_database_password
}

resource "random_password" "ory_kratos_database_password" {
  # Kept at the shared password's length: changing it would regenerate it.
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "random_password" "ory_hydra_database_password" {
  length           = 24
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "random_password" "ory_polis_database_password" {
  count            = var.enable_polis ? 1 : 0
  length           = 24
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# 7. Setup dedicated database instance for Materialize
module "database" {
  source                    = "../../modules/database"
  name_prefix               = var.name_prefix
  postgres_version          = "18"
  backup_retention_period   = 35
  instance_class            = "db.t3.large"
  allocated_storage         = 50
  max_allocated_storage     = 100
  database_name             = "materialize"
  database_username         = "materialize"
  database_password         = random_password.database_password.result
  multi_az                  = false
  database_subnet_ids       = module.networking.private_subnet_ids
  vpc_id                    = module.networking.vpc_id
  cluster_name              = module.eks.cluster_name
  cluster_security_group_id = module.eks.cluster_security_group_id
  node_security_group_id    = module.eks.node_security_group_id

  tags = var.tags
}

# Separate RDS instance for Ory Kratos
module "ory_kratos_database" {
  source                    = "../../modules/database"
  name_prefix               = "${var.name_prefix}-ory-kratos"
  postgres_version          = "18"
  backup_retention_period   = 35
  instance_class            = "db.t3.small"
  allocated_storage         = 20
  max_allocated_storage     = 50
  database_name             = "kratos"
  database_username         = "oryadmin"
  database_password         = random_password.ory_kratos_database_password.result
  multi_az                  = false
  database_subnet_ids       = module.networking.private_subnet_ids
  vpc_id                    = module.networking.vpc_id
  cluster_name              = module.eks.cluster_name
  cluster_security_group_id = module.eks.cluster_security_group_id
  node_security_group_id    = module.eks.node_security_group_id

  tags = var.tags
}

# Separate RDS instance for Ory Hydra
module "ory_hydra_database" {
  source                    = "../../modules/database"
  name_prefix               = "${var.name_prefix}-ory-hydra"
  postgres_version          = "18"
  backup_retention_period   = 35
  instance_class            = "db.t3.small"
  allocated_storage         = 20
  max_allocated_storage     = 50
  database_name             = "hydra"
  database_username         = "oryadmin"
  database_password         = random_password.ory_hydra_database_password.result
  multi_az                  = false
  database_subnet_ids       = module.networking.private_subnet_ids
  vpc_id                    = module.networking.vpc_id
  cluster_name              = module.eks.cluster_name
  cluster_security_group_id = module.eks.cluster_security_group_id
  node_security_group_id    = module.eks.node_security_group_id

  tags = var.tags
}

# Separate RDS instance for Ory Polis (one-DB-per-instance).
module "ory_polis_database" {
  count  = var.enable_polis ? 1 : 0
  source = "../../modules/database"

  name_prefix               = "${var.name_prefix}-ory-polis"
  postgres_version          = "18"
  backup_retention_period   = 35
  instance_class            = "db.t3.small"
  allocated_storage         = 20
  max_allocated_storage     = 50
  database_name             = "polis"
  database_username         = "oryadmin"
  database_password         = random_password.ory_polis_database_password[0].result
  multi_az                  = false
  database_subnet_ids       = module.networking.private_subnet_ids
  vpc_id                    = module.networking.vpc_id
  cluster_name              = module.eks.cluster_name
  cluster_security_group_id = module.eks.cluster_security_group_id
  node_security_group_id    = module.eks.node_security_group_id

  tags = var.tags
}

# 8. Setup S3 bucket for Materialize
module "storage" {
  source               = "../../modules/storage"
  name_prefix          = var.name_prefix
  bucket_force_destroy = true

  # For testing purposes, we are disabling versioning to allow for easier cleanup.
  # SSE-S3 encryption remains enabled by default for this example.
  enable_bucket_versioning = false
  # Shorter than the module default of 30 days, since this example keeps no
  # noncurrent versions worth restoring.
  noncurrent_version_expiration_days = 7
  enable_bucket_encryption           = true

  # IRSA configuration
  oidc_provider_arn         = module.eks.oidc_provider_arn
  cluster_oidc_issuer_url   = module.eks.cluster_oidc_issuer_url
  service_account_namespace = local.materialize_instance_namespace
  service_account_name      = local.materialize_instance_name

  tags = var.tags
}

# 9. Setup Materialize instance
locals {
  # Materialize's MCP endpoint, which self-registered MCP clients are granted as
  # their audience when dynamic client registration is on.
  mcp_audience = var.ory_enable_dynamic_client_registration ? ["https://${local.hostnames.console}/api/mcp"] : []

  # Which provider Materialize trusts. var.direct_oidc wins when set, so an
  # existing provider stays authoritative while Ory runs beside it; clearing it
  # is the cutover.
  materialize_oidc_parameters = var.direct_oidc != null ? {
    oidc_issuer               = var.direct_oidc.issuer
    oidc_audience             = jsonencode(var.direct_oidc.audience)
    oidc_authentication_claim = var.direct_oidc.authentication_claim
    console_oidc_client_id    = var.direct_oidc.console_client_id
    console_oidc_scopes       = var.direct_oidc.scopes
    } : {
    oidc_issuer                  = module.ory.hydra_external_url
    oidc_audience                = jsonencode(concat([module.ory.oauth2_client_id], local.mcp_audience))
    oidc_authentication_claim    = "email"
    console_oidc_client_id       = module.ory.oauth2_client_id
    console_oidc_scopes          = "openid email"
    oidc_group_role_sync_enabled = "true"
  }
}

module "materialize_instance" {
  source               = "../../../kubernetes/modules/materialize-instance"
  environmentd_version = var.materialize_version
  instance_name        = local.materialize_instance_name
  instance_namespace   = local.materialize_instance_namespace
  metadata_backend_url = local.metadata_backend_url
  persist_backend_url  = local.persist_backend_url

  enable_network_policies = true
  monitoring_namespace    = local.monitoring_namespace

  # Rollout configuration
  force_rollout   = var.force_rollout
  request_rollout = var.request_rollout

  # Use OIDC authentication via Ory Hydra, or var.direct_oidc when set. The
  # external_login_password is still required as a fallback for the mz_system
  # admin user.
  external_login_password_mz_system = random_password.external_login_password_mz_system.result
  authenticator_kind                = "Oidc"

  # AWS IAM role annotation for service account
  service_account_annotations = {
    "eks.amazonaws.com/role-arn" = module.storage.materialize_s3_role_arn
  }

  license_key = var.license_key

  issuer_ref = local.cert_issuer
  # Internal mTLS has cluster.local SANs which public ACME issuers can't sign,
  # so always route the internal cert spec through the self-signed cluster issuer.
  internal_issuer_ref = {
    name = module.self_signed_cluster_issuer.issuer_name
    kind = "ClusterIssuer"
  }

  # Browser-facing SANs. balancerd is reached from the console JS in the
  # browser, so it also needs a publicly trusted cert + DNS record.
  console_extra_dns_names   = [local.hostnames.console]
  balancerd_extra_dns_names = [local.hostnames.balancerd]

  # OIDC config; with Ory, client_id is the Hydra Maester-generated UUID read
  # from the OAuth2 client Secret (var.direct_oidc supplies its own).
  # system_parameters can also set any of the parameters listed at
  # https://materialize.com/docs/sql/alter-system-set/#key-configuration-parameters
  system_parameters = local.materialize_oidc_parameters

  balancerd_parameters = var.balancerd_parameters

  # Wire the materialize -> ory NetworkPolicy.
  ory_namespace = local.ory_namespace

  depends_on = [
    module.operator,
    module.aws_lbc,
    module.nodepool_materialize,
    module.coredns,
  ]
}

# 10. Setup Observability Stack (Grafana, Loki, Thanos, Alloy)
module "monitoring" {
  count  = var.enable_observability ? 1 : 0
  source = "../../modules/monitoring"

  name_prefix = var.name_prefix
  region      = var.aws_region
  # Part of the telemetry bucket names, which live in this account's regional
  # namespace. Resolved here rather than inside the module because the
  # `depends_on` below would otherwise defer the lookup to apply time and leave
  # the bucket name unknown at plan — which plans a bucket replacement.
  account_id = data.aws_caller_identity.current.account_id

  # Matches what these examples already pass to `module.storage`. Loki and
  # Thanos start writing immediately, and neither S3 nor GCS will delete a
  # non-empty bucket, so without this `terraform destroy` wedges on the
  # telemetry buckets. Set to false for anything you cannot afford to lose.
  bucket_force_destroy = true

  namespace = module.monitoring_crds.namespace
  # module.monitoring_crds creates the namespace and installs the CRDs, ahead of
  # the components whose ServiceMonitors need them.
  create_namespace       = false
  enable_monitoring_crds = false

  cluster_name            = module.eks.cluster_name
  oidc_provider_arn       = module.eks.oidc_provider_arn
  cluster_oidc_issuer_url = module.eks.cluster_oidc_issuer_url

  node_selector = local.generic_node_labels
  storage_class = module.ebs_csi_driver.storage_class_name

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
  materialize_operator_namespace = local.operator_namespace

  # The metadata database, which the postgres-exporter watches as `consensus`
  # beside Grafana's, and whose provider metrics the recording rules read when
  # the provider pull is on. The exporter connects as the user Materialize does;
  # see `enable_postgres_exporter` for a role that can only read statistics.
  metadata_database = {
    resource_id = module.database.db_instance_id
    host        = split(":", module.database.db_instance_endpoint)[0]
    port        = module.database.db_instance_port
    database    = module.database.db_instance_name
    user        = module.database.db_instance_username
  }
  metadata_database_password = random_password.database_password.result

  # A dedicated RDS instance for Grafana's own state. RDS has no API for adding
  # a database to an existing instance, so this is separate from
  # `module.database` rather than a second database inside it.
  grafana_database = {
    vpc_id                    = module.networking.vpc_id
    subnet_ids                = module.networking.private_subnet_ids
    cluster_name              = module.eks.cluster_name
    cluster_security_group_id = module.eks.cluster_security_group_id
    node_security_group_id    = module.eks.node_security_group_id

    # Unlike the `simple` example, leave a recovery snapshot behind on destroy.
    # This holds every service-account token and alert rule anyone built.
    skip_final_snapshot = false
  }

  # Off by default: the monitoring module refuses a public Grafana with an
  # unrestricted allowlist, and this is the acknowledgement that lifts it.
  # See `grafana_allow_public_access`.
  additional_values = var.grafana_allow_public_access ? [
    yamlencode({ connections = { grafana = { allowPublicAccess = true } } })
  ] : []

  # An NLB this module creates and owns — see `grafana_load_balancer`. The Service
  # stays ClusterIP; a TargetGroupBinding attaches the target group to it, and the
  # allowlist is security-group rules on the NLB rather than the Service.
  grafana_load_balancer = {
    vpc_id                 = module.networking.vpc_id
    subnet_ids             = var.internal_load_balancer ? module.networking.private_subnet_ids : module.networking.public_subnet_ids
    node_security_group_id = module.eks.node_security_group_id
    ingress_cidr_blocks    = local.ingress_cidrs.grafana

    internal = var.internal_load_balancer
    host     = local.hostnames.grafana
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
  issuer_ref                 = local.hostnames.grafana != null ? local.cert_issuer : null
  issuer_ca                  = local.cert_issuer_ca
  grafana_external_dns_names = local.hostnames.grafana != null ? [local.hostnames.grafana] : []

  depends_on = [
    # cert-manager, because the monitoring stack issues Certificates by default
    # and its CRDs have to exist before the Helm release renders them. Without
    # this the two race, and the loser fails the apply on an unknown
    # `cert-manager.io/v1` kind rather than waiting.
    module.cert_manager,
    module.operator,
    module.nodepool_generic,
    module.coredns,
    module.ebs_csi_driver,
  ]
}

# Allowlist per group of load balancers: var.ingress_cidr_blocks_by_service where
# set, var.ingress_cidr_blocks otherwise. A null ingress_cidr_blocks stays null.
locals {
  ingress_cidrs = {
    for service in ["console", "balancerd", "grafana"] :
    service => var.ingress_cidr_blocks_by_service[service] != null ? var.ingress_cidr_blocks_by_service[service] : var.ingress_cidr_blocks
  }
}

# 11. Setup dedicated NLB for Materialize instance
module "materialize_nlb" {
  source = "../../modules/nlb"

  instance_name                    = local.materialize_instance_name
  name_prefix                      = var.name_prefix
  namespace                        = local.materialize_instance_namespace
  subnet_ids                       = var.internal_load_balancer ? module.networking.private_subnet_ids : module.networking.public_subnet_ids
  internal                         = var.internal_load_balancer
  enable_cross_zone_load_balancing = true
  vpc_id                           = module.networking.vpc_id
  mz_resource_id                   = module.materialize_instance.instance_resource_id
  node_security_group_id           = module.eks.node_security_group_id
  ingress_cidr_blocks              = var.ingress_cidr_blocks
  console_ingress_cidr_blocks      = local.ingress_cidrs.console
  balancerd_ingress_cidr_blocks    = local.ingress_cidrs.balancerd

  # Serve the console on 443 (the canonical HTTPS port) so browser OIDC
  # redirects to https://<materialize_console_fqdn>/auth/callback resolve without
  # a :8080 suffix, and CORS origins match Hydra's cors_allowed_origins. The
  # target group + pod port stay 8080.
  console_listener_port = 443

  tags = var.tags
}

# Records for the browser-facing hostnames in an existing Route 53 zone, and
# cert-manager's DNS-01 identity when var.dns.letsencrypt is set. Only names go
# into subdomains; the load balancer addresses go into records, so the names can
# feed Materialize and Ory, whose load balancers answer on them, without a cycle.
# The load balancers answer on DNS names, so every record is a CNAME.
module "dns" {
  count  = var.dns != null ? 1 : 0
  source = "../../modules/dns"

  name_prefix = var.name_prefix
  zone_id     = var.dns.zone_id
  stem_domain = var.dns.stem_domain

  subdomains = {
    console   = { subdomain = local.dns_subdomains.console, type = "CNAME" }
    balancerd = { subdomain = local.dns_subdomains.balancerd, type = "CNAME" }
    auth      = { subdomain = local.dns_subdomains.auth, type = "CNAME" }
    hydra     = { subdomain = local.dns_subdomains.hydra, type = "CNAME" }
    kratos    = { subdomain = local.dns_subdomains.kratos, type = "CNAME" }
    polis     = { subdomain = local.dns_subdomains.polis, type = "CNAME", create = var.enable_polis }
    # Grafana's NLB exists only with the observability stack.
    grafana = { subdomain = local.dns_subdomains.grafana, type = "CNAME", create = var.enable_observability }
  }
  records = merge(
    {
      console   = [module.materialize_nlb.nlb_dns_name]
      balancerd = [module.materialize_nlb.nlb_dns_name]
      auth      = [module.ory.lb_addresses.ui.hostname]
      hydra     = [module.ory.lb_addresses.hydra.hostname]
      kratos    = [module.ory.lb_addresses.kratos.hostname]
    },
    var.enable_polis ? { polis = [module.ory.lb_addresses.polis.hostname] } : {},
    var.enable_observability ? { grafana = [module.monitoring[0].grafana_load_balancer_address] } : {},
  )

  cert_manager_dns01 = local.letsencrypt ? {
    oidc_provider_arn       = module.eks.oidc_provider_arn
    cluster_oidc_issuer_url = module.eks.cluster_oidc_issuer_url
  } : null

  tags = var.tags
}

# Ory stack (Kratos + Hydra + selfservice UI + Materialize bridge).
# Example feeds cloud-specific inputs (DSNs, LB annotations, cert issuer)
# and reads back the OIDC issuer URL + OAuth2 client id from its outputs.
module "ory" {
  source = "../../../kubernetes/modules/ory-stack"

  enable_service_monitors = var.enable_ory_service_monitors && module.monitoring_crds.crds_installed
  monitoring_namespace    = module.monitoring_crds.namespace

  namespace = local.ory_namespace

  hydra_fqdn  = local.hostnames.hydra
  kratos_fqdn = local.hostnames.kratos
  ui_fqdn     = local.hostnames.auth

  # Kratos and the selfservice UI are on separate hostnames, so the session
  # cookie needs a domain covering both.
  kratos_cookie_domain = local.kratos_cookie_domain

  kratos_dsn = local.ory_kratos_dsn
  hydra_dsn  = local.ory_hydra_dsn

  # Polis (SAML-to-OIDC bridge). Off by default.
  enable_polis = var.enable_polis
  polis_fqdn   = var.enable_polis ? local.hostnames.polis : null
  polis_dsn    = local.ory_polis_dsn

  polis_helm_values = var.polis_helm_values

  oel_registry    = var.ory_oel_registry
  oel_image_tag   = var.ory_oel_image_tag
  license_key_jwt = var.license_key

  cert_issuer_ref                 = local.cert_issuer
  cert_issuer_signs_cluster_local = var.cert_issuer_ref == null && !local.letsencrypt

  # Materialize integration: OAuth2 client CRD + ingress from Materialize to Hydra.
  materialize_namespace    = local.materialize_instance_namespace
  materialize_console_fqdn = local.hostnames.console

  # MCP clients such as Claude Code register themselves and get the MCP endpoint
  # as their audience.
  enable_dynamic_client_registration = var.ory_enable_dynamic_client_registration
  dcr_audience_allowlist             = local.mcp_audience

  # AWS LBC settings: load_balancer_class routes the Service through the LBC,
  # externalTrafficPolicy = Local preserves client source IPs through the NLB.
  lb_annotations             = local.ory_lb_annotations
  lb_load_balancer_class     = "service.k8s.aws/nlb"
  lb_external_traffic_policy = "Local"

  # Firewall the public Ory NLBs like the Materialize ones. The LBC turns
  # loadBalancerSourceRanges into the NLB security group's inbound rules.
  # Polis keeps its own allowlist when ory_polis_source_ranges is set or
  # okta-scim-source-ranges.json exists (Okta's SCIM egress plus your ranges),
  # so a default console allowlist of 0.0.0.0/0 never reopens a Polis locked
  # to Okta.
  lb_overrides = merge(
    var.internal_load_balancer || local.ory_lb_source_ranges == null ? {} : {
      for role in ["hydra", "kratos", "ui", "polis"] : role => { source_ranges = local.ory_lb_source_ranges }
    },
    length(local.polis_lb_source_ranges) > 0 ? {
      polis = { source_ranges = local.polis_lb_source_ranges }
    } : {},
  )

  node_selector = local.generic_node_labels

  upstream_identity_providers = var.upstream_identity_providers
  # The SAML IdP metadata lives in idp-metadata.xml rather than inline in
  # tfvars; inject it into each SAML provider here.
  saml_providers = [
    for p in var.saml_providers : merge(p, {
      raw_idp_metadata_xml = file("${path.module}/idp-metadata.xml")
    })
  ]

  depends_on = [
    module.coredns,
    module.aws_lbc,
  ]
}

# State migration: the ory -> materialize egress NetworkPolicy moved from
# ory-stack to materialize-instance. The console HTTPS LoadBalancer that used
# to live in ory-stack is destroyed on apply; the existing shared NLB
# (module.materialize_nlb) is retargeted so its console listener binds to 443
# instead of 8080. NLB DNS name is preserved.
moved {
  from = module.ory.kubernetes_network_policy_v1.materialize_to_ory_egress[0]
  to   = module.materialize_instance.kubernetes_network_policy_v1.allow_ory_egress[0]
}

locals {
  materialize_instance_namespace = "materialize-environment"
  operator_namespace             = "materialize"
  materialize_instance_name      = "main"

  monitoring_namespace = "monitoring"

  # Common node scheduling configuration
  base_node_labels = {
    "workload" = "base"
  }

  generic_node_labels = {
    "workload" = "generic"
  }

  materialize_node_labels = {
    "materialize.cloud/swap" = "true"
    "workload"               = "materialize-instance"
  }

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

  database_statement_timeout = "15min"

  metadata_backend_url = format(
    "postgres://%s:%s@%s/%s?sslmode=require&options=-c%%20statement_timeout%%3D%s",
    module.database.db_instance_username,
    urlencode(random_password.database_password.result),
    module.database.db_instance_endpoint,
    module.database.db_instance_name,
    local.database_statement_timeout
  )

  persist_backend_url = format(
    "s3://%s/system:serviceaccount:%s:%s",
    module.storage.bucket_name,
    local.materialize_instance_namespace,
    local.materialize_instance_name
  )

  ami_selector_terms = [{ "alias" : "bottlerocket@latest" }]

  instance_types_base        = ["t4g.medium"]
  instance_types_generic     = ["t4g.xlarge"]
  instance_types_materialize = ["r7gd.2xlarge"]

  nodeclass_name_generic     = "generic"
  nodeclass_name_materialize = "materialize"

  kubeconfig_data = jsonencode({
    "apiVersion" : "v1",
    "kind" : "Config",
    "clusters" : [
      {
        "name" : module.eks.cluster_name,
        "cluster" : {
          "certificate-authority-data" : module.eks.cluster_certificate_authority_data,
          "server" : module.eks.cluster_endpoint,
        },
      },
    ],
    "contexts" : [
      {
        "name" : module.eks.cluster_name,
        "context" : {
          "cluster" : module.eks.cluster_name,
          "user" : module.eks.cluster_name,
        },
      },
    ],
    "current-context" : module.eks.cluster_name,
    "users" : [
      {
        "name" : module.eks.cluster_name,
        "user" : {
          "exec" : {
            "apiVersion" : "client.authentication.k8s.io/v1beta1",
            "command" : "aws",
            "args" : [
              "eks",
              "get-token",
              "--cluster-name",
              module.eks.cluster_name,
              "--region",
              var.aws_region,
              "--profile",
              var.aws_profile,
            ]
          }
        },
      },
    ],
  })

  # Ory database DSNs
  ory_kratos_dsn = format(
    "postgres://%s:%s@%s/%s?sslmode=require",
    module.ory_kratos_database.db_instance_username,
    urlencode(random_password.ory_kratos_database_password.result),
    module.ory_kratos_database.db_instance_endpoint,
    "kratos"
  )

  ory_hydra_dsn = format(
    "postgres://%s:%s@%s/%s?sslmode=require",
    module.ory_hydra_database.db_instance_username,
    urlencode(random_password.ory_hydra_database_password.result),
    module.ory_hydra_database.db_instance_endpoint,
    "hydra"
  )

  # uselibpqcompat=true keeps sslmode=require at libpq semantics (encrypt, don't verify).
  ory_polis_dsn = var.enable_polis ? format(
    "postgres://%s:%s@%s/%s?sslmode=require&uselibpqcompat=true",
    module.ory_polis_database[0].db_instance_username,
    urlencode(random_password.ory_polis_database_password[0].result),
    module.ory_polis_database[0].db_instance_endpoint,
    "polis"
  ) : null

  ory_namespace = "ory"

  # cert-manager ClusterIssuer for browser-facing TLS: var.cert_issuer_ref when
  # set, the Let's Encrypt issuer when var.dns.letsencrypt is set, and the
  # built-in self-signed issuer otherwise.
  letsencrypt = try(var.dns.letsencrypt, null) != null
  cert_issuer = var.cert_issuer_ref != null ? {
    name = var.cert_issuer_ref.name
    kind = var.cert_issuer_ref.kind
    } : local.letsencrypt ? {
    name = module.letsencrypt_cluster_issuer[0].issuer_name
    kind = "ClusterIssuer"
    } : {
    name = module.self_signed_cluster_issuer.issuer_name
    kind = "ClusterIssuer"
  }
  # How the monitoring stack's scrape of Grafana trusts local.cert_issuer's
  # certificates: the system roots for a public issuer, and for the self-signed
  # issuer, the CA cert-manager writes into each certificate Secret's ca.crt.
  cert_issuer_ca = var.cert_issuer_ref != null ? var.cert_issuer_ref.ca : local.letsencrypt ? "public" : "secret"

  # Browser-facing hostnames: from var.dns when it is set, and from the
  # per-hostname variables otherwise. "@" is the stem domain itself.
  dns_subdomains = merge({
    console   = "@"
    balancerd = "balancerd"
    hydra     = "hydra"
    kratos    = "kratos"
    auth      = "auth"
    polis     = "polis"
    grafana   = "grafana"
  }, try(var.dns.subdomains, {}))

  hostnames = var.dns != null ? module.dns[0].fqdns : merge(
    # Validation requires these five when var.dns is unset, but static analysis
    # evaluates their null defaults regardless, so a null becomes "" here rather
    # than reaching the string templates that build Ory's and the console's URLs.
    {
      for key, name in {
        console   = var.materialize_console_fqdn
        balancerd = var.materialize_balancerd_fqdn
        hydra     = var.ory_hydra_fqdn
        kratos    = var.ory_kratos_fqdn
        auth      = var.ory_ui_fqdn
      } : key => name == null ? "" : name
    },
    {
      polis   = var.ory_polis_fqdn
      grafana = var.grafana_host
    },
  )

  kratos_cookie_domain = var.ory_kratos_cookie_domain != null ? var.ory_kratos_cookie_domain : module.dns[0].stem_domain

  # Sources allowed through the public Ory NLBs: the console's allowlist plus
  # the cluster itself. Pods that call the Ory hostnames reach these NLBs from
  # the VPC, and an internet-facing NLB sees them as the NAT gateways' public
  # IPs. A null console allowlist leaves the NLBs unrestricted.
  ory_lb_source_ranges = local.ingress_cidrs.console == null ? null : concat(
    local.ingress_cidrs.console,
    [for ip in module.networking.nat_public_ips : "${ip}/32"],
    [module.networking.vpc_cidr_block],
  )

  # Okta's SCIM egress ranges (generate with scripts/update-okta-ip-ranges.sh),
  # plus any operator ranges, applied as the Polis LB allowlist.
  okta_scim_source_ranges = fileexists("${path.module}/okta-scim-source-ranges.json") ? jsondecode(file("${path.module}/okta-scim-source-ranges.json")) : []
  polis_lb_source_ranges  = concat(local.okta_scim_source_ranges, var.ory_polis_source_ranges)

  # AWS LBC annotations for the Ory NLBs (module.ory).
  ory_lb_annotations = merge(
    {
      "service.beta.kubernetes.io/aws-load-balancer-type"            = "external"
      "service.beta.kubernetes.io/aws-load-balancer-nlb-target-type" = "ip"
      "service.beta.kubernetes.io/aws-load-balancer-scheme"          = var.internal_load_balancer ? "internal" : "internet-facing"
    },
    var.internal_load_balancer ? {} : {
      "service.beta.kubernetes.io/aws-load-balancer-ip-address-type" = "ipv4"
    },
  )

}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
