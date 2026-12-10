/**
 * # Tailscale Service for Materialize
 *
 * Publishes a Materialize environment on a tailnet as a Tailscale Service:
 * the console over HTTPS at `<service_name>.<tailnet_dns_name>` with a
 * certificate Tailscale issues, and pgwire as TCP on the same name. Pair it
 * with a cloud module that runs the connectors hosting the service, such as
 * `gcp/modules/tailscale-connector`.
 *
 * A service keeps its name and addresses however often the connectors behind
 * it are replaced, and several connectors can host it at once. Clients need
 * nothing beyond being on the tailnet with a grant to the service.
 *
 * The module creates:
 *
 * - the Tailscale Service,
 * - a federated identity (workload identity federation) that trusts one cloud
 *   identity, so connectors join with their cloud ID token instead of a stored
 *   auth key, and
 * - the serve config the connectors apply (`serve_config` output).
 *
 * It does not change the tailnet policy, which the tailnet owner manages.
 * Before applying it, merge the `policy_additions` output into the policy: it
 * defines the connector tags and auto-approves them as hosts of the service
 * (and of any routes), so replaced connectors serve without anyone approving
 * them. The tailnet must also have HTTPS certificates enabled.
 *
 * The module reads the policy at plan time and stops before creating anything
 * if those entries are missing, naming what to add. Reading the policy needs
 * an API key or OAuth client with policy read access; set
 * `check_tailnet_policy = false` to skip the check.
 *
 * Each connector fetches its own Let's Encrypt certificate for the service
 * name the first time it serves HTTPS, which takes about 30 seconds, and
 * keeps it with the rest of its Tailscale state. Let's Encrypt issues at
 * most 5 certificates for the same name per week. The GCP connector module
 * keeps that state on a disk that survives rolling updates and autohealing,
 * so only new connectors order certificates. A connector module that loses
 * its state on replacement would order one per connector per update, and
 * after 5 in a week new connectors couldn't serve the console until the
 * limit reset. pgwire is not affected.
 *
 * ## Usage
 *
 * On GCP, with the connectors in the same VPC as the environment's internal
 * load balancers:
 *
 * ```hcl
 * module "tailscale_connector" {
 *   source = "../../gcp/modules/tailscale-connector"
 *
 *   project_id  = var.project_id
 *   region      = var.region
 *   name_prefix = "mz"
 *   network     = module.networking.network_name
 *   subnetwork  = module.networking.subnets_names[0]
 *
 *   tailscale_client_id = module.tailscale_service.client_id
 *   tailscale_audience  = module.tailscale_service.audience
 *   tags                = module.tailscale_service.tags
 *   serve_config        = module.tailscale_service.serve_config
 * }
 *
 * module "tailscale_service" {
 *   source = "../../tailscale/modules/service"
 *
 *   service_name     = "materialize"
 *   tailnet_dns_name = "tail1234.ts.net"
 *   console_origin   = "https+insecure://${module.load_balancers.console_load_balancer_ip}:8080"
 *   sql_target       = "${module.load_balancers.balancerd_load_balancer_ip}:6875"
 *
 *   issuer  = module.tailscale_connector.oidc_issuer
 *   subject = module.tailscale_connector.oidc_subject
 * }
 * ```
 */

locals {
  service = "svc:${var.service_name}"
  fqdn    = "${var.service_name}.${var.tailnet_dns_name}"

  ports = concat(["tcp:443"], var.sql_target != null ? ["tcp:${var.sql_port}"] : [])

  serve_config = {
    Services = {
      (local.service) = {
        TCP = merge(
          { "443" = { HTTPS = true } },
          var.sql_target != null ? { tostring(var.sql_port) = { TCPForward = var.sql_target } } : {},
        )
        Web = {
          "${local.fqdn}:443" = {
            Handlers = { "/" = { Proxy = var.console_origin } }
          }
        }
      }
    }
  }
}

locals {
  policy_additions = merge(
    {
      tagOwners = { for t in var.tags : t => var.tag_owners }
      autoApprovers = merge(
        { services = { (local.service) = var.tags } },
        length(var.routes) > 0 ? { routes = { for r in var.routes : r => var.tags } } : {},
      )
    },
    length(var.access_sources) > 0 ? {
      grants = [{ src = var.access_sources, dst = [local.service], ip = local.ports }]
    } : {},
  )
}

data "tailscale_acl" "current" {
  count = var.check_tailnet_policy ? 1 : 0
}

locals {
  policy = var.check_tailnet_policy ? jsondecode(data.tailscale_acl.current[0].json) : null

  # Tags with no tagOwners entry. Tailscale refuses a federated identity
  # whose tags aren't defined.
  undefined_tags = [for t in var.tags : t if !contains(keys(try(local.policy.tagOwners, {})), t)]

  # A device is auto-approved when any of its tags is listed.
  service_approved = length(setintersection(
    try(local.policy.autoApprovers.services[local.service], []),
    var.tags,
  )) > 0

  route_approvers = try(local.policy.autoApprovers.routes, {})

  # Routes with no autoApprovers entry, for the route or a CIDR containing
  # it, that lists one of the tags.
  unapproved_routes = [for r in var.routes : r if !anytrue([
    for cidr, approvers in local.route_approvers : try(
      length(setintersection(approvers, var.tags)) > 0
      && tonumber(split("/", cidr)[1]) <= tonumber(split("/", r)[1])
      && cidrhost("${cidrhost(r, 0)}/${split("/", cidr)[1]}", 0) == cidrhost(cidr, 0),
      false,
    )
  ])]
}

# Checks the tailnet policy before anything is created, so a missing entry
# fails the plan with what to add rather than failing partway through the
# apply or leaving connectors waiting for approval.
resource "terraform_data" "policy_check" {
  count = var.check_tailnet_policy ? 1 : 0

  input = local.service

  lifecycle {
    precondition {
      condition     = length(local.undefined_tags) == 0
      error_message = "The tailnet policy has no tagOwners entry for ${join(", ", local.undefined_tags)}. Add these entries (the policy_additions output) to the tailnet policy, then plan again: ${jsonencode(local.policy_additions)}"
    }
    precondition {
      condition     = local.service_approved
      error_message = "The tailnet policy's autoApprovers.services doesn't let ${join(" or ", var.tags)} host ${local.service}, so new connectors would wait for manual approval. Add these entries (the policy_additions output) to the tailnet policy, then plan again: ${jsonencode(local.policy_additions)}"
    }
    precondition {
      condition     = length(local.unapproved_routes) == 0
      error_message = "The tailnet policy's autoApprovers.routes doesn't let ${join(" or ", var.tags)} advertise ${join(", ", local.unapproved_routes)}. Add these entries (the policy_additions output) to the tailnet policy, then plan again: ${jsonencode(local.policy_additions)}"
    }
  }
}

resource "tailscale_service" "this" {
  name    = local.service
  comment = "Materialize ${var.service_name}"
  ports   = local.ports

  depends_on = [terraform_data.policy_check]
}

resource "tailscale_federated_identity" "connector" {
  description        = "Materialize connector ${var.service_name}"
  scopes             = ["auth_keys"]
  tags               = var.tags
  issuer             = var.issuer
  subject            = var.subject
  custom_claim_rules = length(var.custom_claim_rules) > 0 ? var.custom_claim_rules : null

  depends_on = [terraform_data.policy_check]
}
