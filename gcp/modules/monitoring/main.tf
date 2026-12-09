# Deploys the `materialize-monitoring` observability stack on GKE: Grafana
# dashboards, Prometheus-compatible metrics via Thanos, logs via Loki, and the
# Alloy collection pipeline.
#
# This module owns the GCP side — one GCS bucket per backend, a Google service
# account per backend, and the Workload Identity bindings that let the in-cluster
# service accounts impersonate them — and delegates everything inside the cluster
# to the cloud-agnostic module that ships alongside the chart in the
# `materialize-monitoring` repository. Nothing here names a Helm value path; that
# knowledge lives next to the chart, so a chart change and its Terraform
# consequence land together.
#
# Replaces the previous `kubernetes/modules/prometheus` and
# `kubernetes/modules/grafana`, which vendored a point-in-time dashboard copy and
# a legacy scrape config, collected metrics only, and ran a single Prometheus on
# a ReadWriteOnce volume with 15 days of retention.
#
# Operational notes:
#
#   * Workload Identity must be enabled on the cluster (`workload_pool` set on
#     the GKE cluster). Without it the bindings below exist but the pods still
#     fall back to the node service account.
#   * The `monitoring` namespace is created by the `monitoring-crds` module in
#     the supported topology, so `create_namespace` defaults to false. That
#     module also installs the CRDs, ahead of every component that ships a
#     ServiceMonitor, so the examples pass `enable_monitoring_crds = false`
#     here. Pass its `namespace` output as `namespace`, or keep a `depends_on`
#     for it, or the release can race the namespace.
#   * The operator module also installs metrics-server, which the Materialize
#     Console depends on for cluster metrics. If you disable it there, set
#     `install_metrics_server = true` here in the same change.
#   * Bucket *retention* is off by default, but housekeeping always runs.
#     Deleting noncurrent versions is unconditional, because nothing else ever
#     reclaims them. Soft delete is explicitly disabled for the same reason it
#     exists — it bills as stored bytes and duplicates the versioning we
#     already configure. The multipart-abort rule is a safety net for the
#     S3-compatible path only; see the comment on the rule itself. Only
#     `logs_retention_days` / `metrics_retention_days` are opt-in: Loki and
#     Thanos both enforce their own retention, and Thanos keeps blocks per
#     downsampling resolution (raw / 5m / 1h), so a bucket rule deleting sooner
#     removes blocks the compactor still references.
#   * Grafana is ClusterIP unless `grafana_load_balancer` is set. Without it,
#     `grafana_url` is in-cluster: reach it with
#     `kubectl -n monitoring port-forward svc/grafana 3000:80` (`3000:443`, over
#     https, when Grafana serves HTTPS) and
#     `terraform output -raw grafana_admin_password`.
#   * `node_selector` reaches every centralized workload but deliberately not
#     the Alloy agent DaemonSet, which must run on every node to collect from
#     it. `tolerations` do reach the agent, since they widen rather than narrow
#     where a pod may run.
#   * GKE does not expose the full cAdvisor and kube-state-metrics surface, so a
#     few percentage-based dashboard panels stay empty. That is a platform
#     limitation, not a misconfiguration.
#
# One bucket per backend rather than one shared with prefixes: Loki and Thanos
# want different lifecycle rules, IAM scoping is tighter, and Loki's
# `bucketNames` are bucket names rather than prefixes.

locals {
  # The chart renders deterministic ServiceAccount names, and the Workload
  # Identity members below have to match them exactly. The monitoring module
  # emits the resolved subjects as an output; these are the same names, needed
  # here before that module exists — passing them the other way would close a
  # dependency cycle.
  service_accounts = {
    loki   = "loki"
    thanos = "thanos-thanos"
  }

  # Not in the map above: the gateway binds to Cloud Monitoring, not a bucket.
  gateway_service_account = "alloy-gateway"

  # One Google service account serves both of the gateway's Cloud Monitoring
  # roles: writing (the export) and reading (the provider pull). It exists when
  # either is on, and each role is granted only for its own feature.
  provider_metrics_enabled = var.provider_metrics != null
  gateway_identity_enabled = var.enable_google_cloud_metrics || local.provider_metrics_enabled

  buckets = {
    loki = {
      name           = "${var.prefix}-mzmon-logs-${random_id.bucket_suffix.hex}"
      retention_days = var.logs_retention_days
    }
    thanos = {
      name           = "${var.prefix}-mzmon-metrics-${random_id.bucket_suffix.hex}"
      retention_days = var.metrics_retention_days
    }
  }
}

# ==============================================================================
# Buckets
# ==============================================================================

# GCS bucket names are global, so a predictable name can be squatted.
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "google_storage_bucket" "telemetry" {
  for_each = local.buckets

  name          = each.value.name
  location      = var.region
  project       = var.project_id
  force_destroy = var.bucket_force_destroy

  # Required for IAM-only access; both backends authenticate as a service
  # account, never with per-object ACLs.
  uniform_bucket_level_access = true

  versioning {
    enabled = var.enable_bucket_versioning
  }

  # Off, not defaulted. New buckets get a 7-day soft-delete retention that is
  # billed as stored bytes, so with versioning and the noncurrent rule below we
  # would pay twice for everything the compactors delete — once as a noncurrent
  # version and again as a soft-deleted object. Versioning is the recovery
  # mechanism we actually configure; this one is invisible and duplicates it.
  soft_delete_policy {
    retention_duration_seconds = 0
  }

  # Retention here is a backstop, not the primary control — see the header.
  dynamic "lifecycle_rule" {
    for_each = each.value.retention_days == null ? [] : [each.value.retention_days]
    content {
      action {
        type = "Delete"
      }
      condition {
        age = lifecycle_rule.value
      }
    }
  }

  # Versioning keeps a copy of every deleted object; without this the bucket
  # grows even as the compactor deletes.
  #
  # Unconditional rather than gated on `enable_bucket_versioning`: turning
  # versioning off does not remove the versions already written, so gating this
  # would strand them in the same apply that stops new ones. On a bucket that
  # was never versioned the condition simply never matches.
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      days_since_noncurrent_time = 7
    }
  }

  # This covers XML API multipart uploads, which is *not* the same thing as
  # resumable uploads — only the former strands billable parts that nothing
  # reclaims. Loki and Thanos talking to GCS natively use the Go client, which
  # does resumable uploads, and those session URIs expire on their own after a
  # week.
  #
  # So this rule does nothing on the default configuration, and is kept as a
  # safety net for the case where something is pointed at these buckets through
  # the S3-compatible XML API instead. `AbortIncompleteMultipartUpload` is one
  # of the three GCS lifecycle actions, alongside `Delete` and
  # `SetStorageClass`, and `age` is one of the three conditions it accepts.
  lifecycle_rule {
    action {
      type = "AbortIncompleteMultipartUpload"
    }
    condition {
      age = 7
    }
  }

  labels = var.labels

  # Buckets created before the random suffix keep their name instead of being replaced.
  lifecycle {
    ignore_changes = [name]
  }
}

# ==============================================================================
# Workload Identity
# ==============================================================================

resource "google_service_account" "telemetry" {
  for_each = local.service_accounts

  # No truncation here on purpose: `var.prefix` is validated at 17 characters,
  # which is exactly what keeps the longest of these (`-mzmon-thanos`) inside
  # the 30-character account_id limit.
  account_id   = "${var.prefix}-mzmon-${each.key}"
  display_name = "materialize-monitoring ${each.key}"
  project      = var.project_id
}

# Scoped to the one bucket that backend owns. objectAdmin rather than admin:
# both backends read, write, and delete objects, but neither needs to
# administer the bucket itself.
resource "google_storage_bucket_iam_member" "telemetry" {
  for_each = local.service_accounts

  bucket = google_storage_bucket.telemetry[each.key].name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.telemetry[each.key].email}"
}

# Lets the in-cluster ServiceAccount impersonate the Google service account.
resource "google_service_account_iam_member" "workload_identity" {
  for_each = local.service_accounts

  service_account_id = google_service_account.telemetry[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.namespace}/${each.value}]"
}

# ==============================================================================
# Google Cloud Monitoring
# ==============================================================================
# Separate from the loop above: the gateway writes and reads metrics, not
# objects, so it gets project-level roles and no bucket.

resource "google_service_account" "gateway" {
  count = local.gateway_identity_enabled ? 1 : 0

  account_id   = substr("${var.prefix}-mzmon-gateway", 0, 30)
  display_name = "materialize-monitoring gateway"
  project      = var.project_id
}

# metricWriter is write-only: it can publish time series and create metric
# descriptors, and cannot read anything back. It is all the export needs: the
# gateway writes OTLP to the Telemetry API (telemetry.googleapis.com), which
# checks this role. That API has to be enabled on the project, which this module
# leaves to the caller, as it does every other API.
resource "google_project_iam_member" "gateway_metric_writer" {
  count = var.enable_google_cloud_metrics ? 1 : 0

  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.gateway[0].email}"
}

# The provider pull lists metric descriptors and time series, and nothing
# narrower than the project exists for either: Cloud Monitoring IAM has no
# per-resource scoping for reads. The chart values are what confine the pull
# to named instances and buckets.
#
# Predefined rather than a custom role holding just those two permissions. A
# deleted custom role keeps its ID reserved for days, which breaks the destroy
# and re-create cycle the examples are built around.
resource "google_project_iam_member" "gateway_monitoring_viewer" {
  count = local.provider_metrics_enabled ? 1 : 0

  project = var.project_id
  role    = "roles/monitoring.viewer"
  member  = "serviceAccount:${google_service_account.gateway[0].email}"
}

resource "google_service_account_iam_member" "gateway_workload_identity" {
  count = local.gateway_identity_enabled ? 1 : 0

  service_account_id = google_service_account.gateway[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.namespace}/${local.gateway_service_account}]"
}

# ==============================================================================
# Provider metrics: what the gateway pulls
# ==============================================================================
# Named, never discovered: the chart pulls exactly these resources. The caller's
# lists come first, and this module's own resources join them unless asked not
# to — they are the monitoring stack's dependencies, and nothing else here knows
# their names.

locals {
  provider_metrics_cloud_sql_instances = local.provider_metrics_enabled ? distinct(concat(
    var.provider_metrics.cloud_sql_instances,
    var.provider_metrics.include_monitoring_resources && local.create_grafana_database ? [module.grafana_database[0].instance_name] : [],
  )) : []

  provider_metrics_gcs_buckets = local.provider_metrics_enabled ? distinct(concat(
    var.provider_metrics.gcs_buckets,
    var.provider_metrics.include_monitoring_resources ? [for k in keys(local.service_accounts) : google_storage_bucket.telemetry[k].name] : [],
  )) : []

  # Optional fields are omitted rather than set to null, so the chart's own
  # defaults survive.
  provider_metrics_values = local.provider_metrics_enabled ? [yamlencode({
    pipeline = {
      metrics = {
        provider = {
          gcp = merge(
            {
              enabled   = true
              projectId = var.project_id
              cloudSql  = { instances = local.provider_metrics_cloud_sql_instances }
              gcs       = { buckets = local.provider_metrics_gcs_buckets }
              compute   = { regions = distinct(var.provider_metrics.compute_regions) }
              loadBalancing = {
                forwardingRules = distinct(var.provider_metrics.forwarding_rules)
                networks        = distinct(var.provider_metrics.load_balancer_networks)
              }
              cloudNat = { gateways = distinct(var.provider_metrics.cloud_nat_gateways) }
            },
            var.provider_metrics.scrape_interval == null ? {} : { scrapeInterval = var.provider_metrics.scrape_interval },
            var.provider_metrics.importance == null ? {} : { metricImportance = var.provider_metrics.importance },
          )
        }
      }
    }
  })] : []
}

# ==============================================================================
# External dependencies: what the stack watches from the inside
# ==============================================================================
# The metadata database is a sibling of this module, so the caller passes it.
# The monitoring module creates the exporter's Secret from these passwords, and
# adds Grafana's own database as a target whenever it configures one with a
# password; nothing here repeats that.

locals {
  # Mirrors the monitoring module's own gate on Grafana's target: a database it
  # points Grafana at, with a password it manages. Plan-known either way.
  postgres_exporter_watches_grafana = local.create_grafana_database || (
    var.grafana_database_host != null && var.grafana_database_password != null
  )

  postgres_exporter_enabled = var.enable_postgres_exporter && (
    var.metadata_database != null || local.postgres_exporter_watches_grafana
  )

  postgres_exporter_targets = var.enable_postgres_exporter && var.metadata_database != null ? [{
    name              = "consensus"
    host              = var.metadata_database.host
    port              = var.metadata_database.port
    database          = var.metadata_database.database
    user              = var.metadata_database.user
    metadata_database = true
  }] : []

  postgres_exporter_passwords = length(local.postgres_exporter_targets) == 0 ? {} : {
    consensus = var.metadata_database_password
  }

  # Declared only where the pull runs: the `cloudsql` adapter reads nothing else,
  # and a declaration with no pull behind it is a render-time warning.
  metadata_databases = local.provider_metrics_enabled && var.metadata_database != null ? [{
    flavor      = "cloudsql"
    resource_id = var.metadata_database.resource_id
  }] : []
}

# ==============================================================================
# The stack
# ==============================================================================

module "monitoring" {
  # Pinned to a released tag. The module and the chart it installs are one
  # release, and the module reads its chart version out of the chart beside it —
  # so this ref alone names the chart version, with nothing to keep in sync.
  #
  # Developing against an unreleased module: point this at a local checkout
  # (`../../../../materialize-monitoring/terraform/modules/materialize-monitoring`)
  # for the duration. It must stay a *relative* path — an absolute one makes
  # Terraform copy the module without the chart directory beside it, and the
  # sizing profiles stop resolving.
  #
  # The `/` in the tag name is why this module floors at Terraform 1.10. Before
  # that fix, Terraform truncated the ref at the first slash and treated the rest
  # as a subdirectory, failing the clone with `pathspec 'materialize-monitoring'
  # did not match` (hashicorp/terraform#35552). See versions.tf.
  #
  # v0.13.0 is where `grafana_database_*` and the chart's `grafana.ingress` /
  # `grafana.service` values land.
  #
  # v1.3.0 is where `enable_postgres_exporter`, `postgres_exporter_*` and
  # `metadata_databases` land.
  #
  # v1.7.0 is where `secret_filter` lands.
  source = "github.com/MaterializeInc/materialize-monitoring//terraform/modules/materialize-monitoring?ref=materialize-monitoring/v1.13.0"

  namespace        = var.namespace
  create_namespace = var.create_namespace

  cluster_name = var.cluster_name

  chart_version = var.chart_version

  # Null on any of these means "use the monitoring module's own default": each
  # is declared `nullable = false` with a default there, and Terraform
  # substitutes the default when a caller passes null. None of the three is
  # reachable through `additional_values`, so without forwarding them a mirrored
  # registry or a cluster that already owns the CRDs has no way through.
  chart_registry         = var.chart_registry
  enable_monitoring_crds = var.enable_monitoring_crds
  install_timeout        = var.install_timeout

  sizing        = var.sizing
  node_selector = var.node_selector
  tolerations   = var.tolerations
  storage_class = var.storage_class
  min_zones     = var.min_zones

  materialize_instance_namespace = var.materialize_instance_namespace
  materialize_operator_namespace = var.materialize_operator_namespace
  install_metrics_server         = var.install_metrics_server

  grafana_admin_password = var.grafana_admin_password

  # In-cluster TLS. `certificates_enabled` issues the material and
  # `internal_tls` decides how far the hops move off plaintext; both default to
  # secure here rather than on the monitoring module, because this repository's
  # examples all install cert-manager and that module's other consumers may not.
  certificates_enabled       = var.certificates_enabled
  internal_tls               = coalesce(var.internal_tls, var.certificates_enabled ? "authenticate" : "off")
  issuer_ref                 = var.issuer_ref
  internal_issuer_ref        = var.internal_issuer_ref
  grafana_external_dns_names = var.grafana_external_dns_names
  certificate_duration       = var.certificate_duration
  certificate_renew_before   = var.certificate_renew_before

  # Explicit rather than inferred from host/password: both are computed here — an
  # instance endpoint and a generated password — so the module cannot decide
  # whether they exist at plan time. These two conditions are plan-known.
  grafana_database_enabled                = local.create_grafana_database || var.grafana_database_host != null
  grafana_database_manage_password_secret = local.create_grafana_database || var.grafana_database_password != null

  # TODO: pass the Grafana Service port through, once the monitoring module takes
  # one. Today the chart decides it (`grafana.service.port`, 80) and nothing here
  # states it, so the two agree only by coincidence.
  #
  # This becomes load-bearing with in-cluster TLS: Grafana stops serving plain
  # HTTP, the Service port moves with it, and anything still assuming 80 points at
  # a port that is no longer there. Deliberately not wired yet — it needs a
  # variable on the monitoring module and a matching chart value, which is a
  # change of its own.
  #
  # grafana_service_port = 80

  grafana_database_host     = local.grafana_database_host
  grafana_database_port     = local.grafana_database_port
  grafana_database_name     = var.grafana_database_name
  grafana_database_user     = var.grafana_database_user
  grafana_database_password = local.grafana_database_effective_password
  grafana_database_ssl_mode = var.grafana_database_ssl_mode

  object_storage = {
    cloud         = "gcp"
    loki_bucket   = google_storage_bucket.telemetry["loki"].name
    thanos_bucket = google_storage_bucket.telemetry["thanos"].name

    loki_service_account_annotations = {
      "iam.gke.io/gcp-service-account" = google_service_account.telemetry["loki"].email
    }
    thanos_service_account_annotations = {
      "iam.gke.io/gcp-service-account" = google_service_account.telemetry["thanos"].email
    }
    # Only set when the gateway talks to Cloud Monitoring; it needs no bucket
    # access.
    gateway_service_account_annotations = local.gateway_identity_enabled ? {
      "iam.gke.io/gcp-service-account" = google_service_account.gateway[0].email
    } : {}
  }

  # No prefix: the export writes `prometheus.googleapis.com/<name>/<kind>`
  # whatever it is given, and `google_cloud_metrics_prefix` is deprecated.
  google_cloud_metrics = var.enable_google_cloud_metrics ? {
    min_importance = var.google_cloud_metrics_min_importance
  } : null

  # Straight pass-through; the monitoring module validates the tiers, the OTLP
  # protocol, and the url-has-no-scheme rule, and rejects a bearer token combined
  # with headers. Credentials never enter the Helm values — that module puts them
  # in the gateway Secret and rolls the gateway when one changes.
  datadog_metrics = var.datadog_metrics
  datadog_api_key = var.datadog_api_key

  otlp_metrics             = var.otlp_metrics
  otlp_auth_header_secrets = var.otlp_auth_header_secrets
  otlp_auth_bearer_token   = var.otlp_auth_bearer_token

  # Straight pass-through as well. The monitoring module validates the preset,
  # durations and template names, maps these onto the chart, and fails the plan
  # when a receiver reads a key `alerting_receiver_secrets` does not set.
  alert_rules               = var.alert_rules
  alerting                  = var.alerting
  alerting_receiver_secrets = var.alerting_receiver_secrets
  alertmanager_namespace    = var.alertmanager_namespace

  # The metadata database, for the postgres-exporter and the recording rules.
  # Credentials reach the exporter's Secret, never the Helm values.
  enable_postgres_exporter    = local.postgres_exporter_enabled
  postgres_exporter_targets   = local.postgres_exporter_targets
  postgres_exporter_passwords = local.postgres_exporter_passwords
  metadata_databases          = local.metadata_databases

  # Straight pass-through; the monitoring module validates the mode. Null keeps
  # that module's default.
  secret_filter = var.secret_filter

  # Computed values ahead of the caller's, so `additional_values` still
  # overrides anything computed here.
  additional_values = concat(
    local.grafana_load_balancer_values,
    local.grafana_https_values,
    local.internal_self_signed_values,
    local.provider_metrics_values,
    var.additional_values,
  )

  depends_on = [
    google_storage_bucket_iam_member.telemetry,
    google_service_account_iam_member.workload_identity,
    google_project_iam_member.gateway_metric_writer,
    google_project_iam_member.gateway_monitoring_viewer,
    google_service_account_iam_member.gateway_workload_identity,
  ]
}

# ==============================================================================
# Grafana state database
# ==============================================================================
# Reuses this repo's own `database` module rather than an inline
# `google_sql_database_instance`, so Grafana's instance gets the same backup,
# maintenance, and private-networking opinions the Materialize database has.

resource "random_password" "grafana_database" {
  count = var.grafana_database != null && var.grafana_database_password == null ? 1 : 0

  length = 32
  # Cloud SQL accepts more, but Grafana reads this out of a mounted file and
  # operators paste it into psql. Alphanumeric avoids both quoting questions.
  special = false
}

module "grafana_database" {
  count  = var.grafana_database == null ? 0 : 1
  source = "../database"

  project_id = var.project_id
  region     = var.region
  prefix     = "${var.prefix}-mzmon-grafana"
  network_id = var.grafana_database.network_id

  tier       = var.grafana_database.tier
  db_version = var.grafana_database.db_version
  edition    = var.grafana_database.edition
  disk_size  = var.grafana_database.disk_size

  backup_enabled                 = var.grafana_database.backup_enabled
  point_in_time_recovery_enabled = var.grafana_database.point_in_time_recovery_enabled

  databases = [{ name = var.grafana_database_name }]
  users     = [{ name = var.grafana_database_user, password = local.grafana_database_password }]

  labels = var.labels
}

locals {
  create_grafana_database = var.grafana_database != null

  # A caller-supplied password wins in both modes; the random one only fills the
  # gap when this module creates the instance and was given none.
  #
  # Not `coalesce`: it errors when every argument is null, which is the default
  # install — no database and no password — so it failed the plan on the one path
  # that has nothing to decide. Null here means "no password", which is what the
  # module's own gates are for.
  grafana_database_password = (
    var.grafana_database_password != null
    ? var.grafana_database_password
    : one(random_password.grafana_database[*].result)
  )

  # Cloud SQL private IP. `host` on an external instance may be a name.
  grafana_database_host = local.create_grafana_database ? (
    module.grafana_database[0].private_ip
  ) : var.grafana_database_host

  grafana_database_port = local.create_grafana_database ? 5432 : var.grafana_database_port

  grafana_database_effective_password = (
    local.create_grafana_database ? local.grafana_database_password : var.grafana_database_password
  )
}

# ==============================================================================
# Grafana load balancer
# ==============================================================================

locals {
  # A GCP load balancer from a Service is L4 — it passes bytes through and
  # terminates nothing — so the scheme is whatever Grafana itself serves. The
  # monitoring module serves HTTPS, with the browser-facing certificate it
  # issues, on Service port 443, under exactly this condition, and sets
  # `security.cookie_secure` with it.
  grafana_https  = var.certificates_enabled && var.issuer_ref != null && length(var.grafana_external_dns_names) > 0
  grafana_scheme = local.grafana_https ? "https" : "http"

  # The module verifies Grafana's certificate on its own scrape against the
  # scraper's system roots, which a publicly trusted issuer chains to. With
  # `issuer_ca = "secret"` the scrape trusts the `ca.crt` cert-manager writes into
  # the certificate's Secret instead. The chart pins `fullnameOverride`, so the
  # Secret's name is static.
  grafana_https_values = local.grafana_https && var.issuer_ca == "secret" ? [yamlencode({
    grafana = {
      serviceMonitor = {
        tlsConfig = {
          ca = { secret = { name = "mzmon-grafana-external-tls", key = "ca.crt" } }
        }
      }
    }
  })] : []

  # The monitoring module signs the internal certificates with `issuer_ref` when
  # `internal_issuer_ref` is null. Here `issuer_ref` is Grafana's browser-facing
  # issuer only, so the chart bootstraps its own root for the internal
  # certificates instead, as it does with no issuer at all. A public ACME issuer
  # can't sign their in-cluster names. The null `issuerRef` removes the key the
  # module composed, because the chart refuses an issuer and a root together.
  internal_self_signed_values = var.certificates_enabled && var.issuer_ref != null && var.internal_issuer_ref == null ? [yamlencode({
    certificates = { internal = { selfSigned = { enabled = true }, issuerRef = null } }
  })] : []

  grafana_service_annotations = var.grafana_load_balancer == null ? {} : merge(
    {
      # The same annotation the `load_balancers` module uses for the console.
      "networking.gke.io/load-balancer-type" = var.grafana_load_balancer.internal ? "Internal" : "External"
    },
    var.grafana_load_balancer.annotations,
  )

  grafana_load_balancer_values = var.grafana_load_balancer == null ? [] : [yamlencode({
    grafana = merge(
      {
        service = merge(
          {
            type                     = "LoadBalancer"
            annotations              = local.grafana_service_annotations
            loadBalancerSourceRanges = var.grafana_load_balancer.ingress_cidr_blocks
          },
          # Pre-allocated, so the address is known at plan time and the module
          # never has to read the Service back to find out where Grafana answers.
          var.grafana_load_balancer.ip == null ? {} : {
            loadBalancerIP = var.grafana_load_balancer.ip
          },
        )
      },
      var.grafana_load_balancer.host == null ? {} : {
        "grafana.ini" = {
          # Grafana builds share links, alert notification links, and OAuth
          # redirect URIs from this. All three break silently when it disagrees
          # with the host users actually reach.
          server = { root_url = "${local.grafana_scheme}://${var.grafana_load_balancer.host}" }
        }
      },
    )
  })]
}

# The load balancer's own address, so `grafana_url` can name where Grafana
# actually answers rather than falling back to the in-cluster Service whenever no
# hostname was supplied.
#
# A data source rather than a resource attribute: the Service is created by Helm
# inside the monitoring module, so Terraform has no handle on it. Read after that
# module, and tolerant of an address that is not assigned yet — the cloud
# provisions the load balancer asynchronously, so the first apply can complete
# before an IP exists. `grafana_url` degrades to the in-cluster name in that
# window, and the next plan picks the address up.
data "kubernetes_service" "grafana" {
  # Not read at all when the address was pre-allocated — that is the whole point
  # of supplying one. Both conditions are plan-known, so this can gate a `count`.
  count = var.grafana_load_balancer == null || var.grafana_load_balancer.ip != null ? 0 : 1

  metadata {
    # The chart pins `grafana.fullnameOverride`, so the name is static.
    name      = "grafana"
    namespace = var.namespace
  }

  depends_on = [module.monitoring]
}

locals {
  # GCP and Azure hand out an IP; the `hostname` branch is there because a
  # cloud-specific annotation can produce one instead.
  grafana_load_balancer_address = try(var.grafana_load_balancer.ip, null) != null ? (
    var.grafana_load_balancer.ip
    ) : one([
      for ing in try(data.kubernetes_service.grafana[0].status[0].load_balancer[0].ingress, []) :
      coalesce(try(ing.hostname, null), try(ing.ip, null))
      if coalesce(try(ing.hostname, null), try(ing.ip, null), "") != ""
  ])
}

# `google_cloud_metrics_prefix` is accepted and ignored for a deprecation
# window, so a root still setting it keeps planning. A warning rather than an
# error, because nothing breaks: the export works, it just cannot honor a prefix.
check "google_cloud_metrics_prefix" {
  assert {
    condition     = var.google_cloud_metrics_prefix == null
    error_message = "google_cloud_metrics_prefix is deprecated and ignored. The Google Cloud export writes OTLP to the Telemetry API, which names every metric prometheus.googleapis.com/<name>/<kind>. Remove it."
  }
}
