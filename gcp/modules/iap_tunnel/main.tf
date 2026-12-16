# IAP TCP forwarding to a Materialize instance's internal load balancers: a
# tunnel destination group, the IAM grants that let principals use it, and
# optionally a firewall rule for IAP's range.
#
# The module's documentation is in .terraform-docs.yml, which generates
# README.md. Edit it there and run .github/scripts/generate-docs.sh.

locals {
  iap_source_range = "35.235.240.0/20"

  addresses = merge(
    { balancerd = var.balancerd_address },
    var.console_address != null ? { console = var.console_address } : {},
  )

  # An address is an IPv4 address or a DNS name, and the destination group
  # takes the two in separate lists.
  cidrs = distinct([for address in values(local.addresses) : "${address}/32" if can(cidrhost("${address}/32", 0))])
  fqdns = distinct([for address in values(local.addresses) : address if !can(cidrhost("${address}/32", 0))])

  ports = distinct(concat(
    [var.sql_port, var.http_port],
    var.console_address != null ? [var.console_port] : [],
  ))

  tunnels = merge(
    {
      sql  = { address = var.balancerd_address, port = var.sql_port }
      http = { address = var.balancerd_address, port = var.http_port }
    },
    var.console_address != null ? {
      console = { address = var.console_address, port = var.console_port }
    } : {},
  )

  tunnel_commands = {
    for name, tunnel in local.tunnels : name => join(" ", [
      "gcloud compute start-iap-tunnel ${tunnel.address} ${tunnel.port}",
      "--local-host-port=localhost:${tunnel.port}",
      "--region=${var.region}",
      "--network=${var.network_name}",
      "--dest-group=${google_iap_tunnel_dest_group.this.group_name}",
      "--project=${var.project_id}",
    ])
  }
}

# The addresses IAP may open tunnels to. Access is granted on this group, so
# its members can reach these addresses and nothing else in the network.
resource "google_iap_tunnel_dest_group" "this" {
  project    = var.project_id
  region     = var.region
  group_name = coalesce(var.dest_group_name, "${var.prefix}-materialize")
  cidrs      = local.cidrs
  fqdns      = local.fqdns
}

resource "google_iap_tunnel_dest_group_iam_member" "accessors" {
  for_each = toset(var.members)

  project    = var.project_id
  region     = google_iap_tunnel_dest_group.this.region
  dest_group = google_iap_tunnel_dest_group.this.group_name
  role       = "roles/iap.tunnelResourceAccessor"
  member     = each.value

  dynamic "condition" {
    for_each = var.access_condition != null ? [var.access_condition] : []
    content {
      title       = condition.value.title
      description = condition.value.description
      expression  = condition.value.expression
    }
  }
}

# Tunnelled connections reach the nodes with a source address in IAP's range.
# Like the load_balancers module's rules, this one targets the nodes by
# service account rather than every instance in the network.
resource "google_compute_firewall" "iap_tunnel" {
  count = var.create_firewall_rule ? 1 : 0

  project     = var.project_id
  name        = "${var.prefix}-iap-tunnel-ingress-rule"
  network     = var.network_name
  description = "Allow IAP TCP forwarding to reach Materialize balancerd and the console through their internal load balancers"
  direction   = "INGRESS"
  allow {
    protocol = "tcp"
    ports    = [for port in local.ports : tostring(port)]
  }
  source_ranges           = [local.iap_source_range]
  target_service_accounts = [var.node_service_account_email]
}
