/**
 * # Tailscale connector (GCP)
 *
 * Runs Tailscale connectors inside a VPC, one VM per zone, each in its own
 * managed instance group. Each connector hosts the Tailscale Service created by
 * `tailscale/modules/service`, proxying the console and pgwire to a
 * Materialize environment's internal load balancers, and can optionally act as
 * a subnet router as well.
 *
 * The connectors hold no Tailscale secret. Each VM fetches a Google ID token
 * for its service account from the metadata server and exchanges it with
 * Tailscale for a single-use auth key, joining as an ephemeral device with the
 * connector tags. The service account has no IAM roles.
 *
 * Without routes, the connectors use userspace networking: the container needs
 * no extra capabilities and the host forwards nothing. With routes, they use
 * kernel networking and the host forwards and source-NATs the routed traffic.
 *
 * Each connector keeps its Tailscale state, including its certificate for the
 * service name, on a small stateful disk. A rolling update or autohealing
 * recreates the VM with the same name and the same disk, so the connector
 * rejoins as the same node and serves with the certificate it already has
 * instead of ordering another from Let's Encrypt. A rolling update recreates
 * the first zone's connector and waits for its VM before recreating the
 * others. Only a new connector, from raising
 * `replicas` or adding a zone, orders a new certificate.
 *
 * Each connector serves Tailscale's `/healthz` on `health_check_port`. It
 * returns 200 once the connector has joined the tailnet. After
 * `autohealing_initial_delay`, a VM that fails the check for about 30 seconds
 * is recreated, for example one whose Tailscale container is stuck. A rolling
 * update also waits for the first zone's connector to pass the check before
 * recreating the others.
 *
 * The VMs have no public IP. Their only inbound traffic is Google's health
 * checks: one VPC firewall rule admits Google's health-check ranges to
 * `health_check_port` on the connectors' service account, and the same rule
 * on each VM's host firewall. Nothing else listens on that port. Tailscale
 * dials out, so the subnetwork needs outbound internet access (for example
 * Cloud NAT). Traffic reaches the load balancers from the connectors' own
 * addresses.
 */

resource "google_service_account" "connector" {
  project      = var.project_id
  account_id   = "${var.name_prefix}-tailscale"
  display_name = "Tailscale connector (${var.name_prefix})"
}

locals {
  routing = length(var.routes) > 0

  # Not secret: the client ID only works with an ID token for this service
  # account.
  tailscale_env = join("\n", concat(
    [
      "TS_CLIENT_ID=${var.tailscale_client_id}",
      "TS_AUDIENCE=${var.tailscale_audience}",
      "TS_EXTRA_ARGS=--advertise-tags=${join(",", var.tags)}",
      "TS_SERVE_CONFIG=/etc/tailscale/serve.json",
      # The stateful disk, mounted into the container. Keeps the node and
      # its certificate across restarts, reboots and replacements.
      "TS_STATE_DIR=/var/lib/tailscale",
      # The connectors resolve with the VPC's DNS, not the tailnet's.
      "TS_ACCEPT_DNS=false",
      "TS_USERSPACE=${local.routing ? "false" : "true"}",
      # /healthz returns 200 once the node has a tailnet address, and 503
      # before that. It's the only endpoint on this port.
      "TS_ENABLE_HEALTH_CHECK=true",
      "TS_LOCAL_ADDR_PORT=0.0.0.0:${var.health_check_port}",
    ],
    local.routing ? ["TS_ROUTES=${join(",", var.routes)}"] : [],
    [""],
  ))

  kernel_flags = local.routing ? "--cap-add NET_ADMIN --cap-add NET_RAW --device /dev/net/tun " : ""

  # Routing only. Set on the host because the container's /proc/sys is
  # read-only, and because Docker sets the host's FORWARD policy to DROP while
  # the container's iptables may write to a different backend than the
  # host's. src_valid_mark lets Tailscale's connmark rule get forwarded
  # replies past COS's strict reverse-path filter.
  routing_setup = [
    "sysctl -w net.ipv4.ip_forward=1",
    "sysctl -w net.ipv6.conf.all.forwarding=1",
    "sysctl -w net.ipv4.conf.all.src_valid_mark=1",
    "iptables -w -I FORWARD 1 -i tailscale0 -j ACCEPT",
    "iptables -w -I FORWARD 1 -o tailscale0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT",
    "iptables -w -t nat -A POSTROUTING -s 100.64.0.0/10 ! -o tailscale0 -j MASQUERADE",
  ]

  # The state disk's device and mount point. COS allows mounts under
  # /mnt/disks. The disk is formatted only if it has no filesystem yet, so a
  # recreated VM keeps the state on it.
  state_device    = "/dev/disk/by-id/google-${local.state_disk_name}"
  state_mount     = "/mnt/disks/${local.state_disk_name}"
  state_disk_name = "tailscale-state"

  mount_state = [
    "blkid ${local.state_device} || mkfs.ext4 -F -m 0 ${local.state_device}",
    "mkdir -p ${local.state_mount}",
    "mountpoint -q ${local.state_mount} || mount -o discard,defaults ${local.state_device} ${local.state_mount}",
  ]

  cloud_init = "#cloud-config\n${yamlencode({
    write_files = [
      {
        path        = "/etc/tailscale/env"
        permissions = "0644"
        content     = local.tailscale_env
      },
      {
        path        = "/etc/tailscale/serve.json"
        permissions = "0644"
        content     = var.serve_config
      },
      {
        path        = "/etc/systemd/system/tailscale.service"
        permissions = "0644"
        content = templatefile("${path.module}/templates/tailscale.service.tftpl", {
          image        = var.tailscale_image
          kernel_flags = local.kernel_flags
          state_mount  = local.state_mount
        })
      },
    ]
    runcmd = concat(
      local.mount_state,
      # COS's host firewall drops inbound traffic except SSH; admit the
      # health checkers to /healthz only.
      [for r in local.health_check_ranges : "iptables -w -A INPUT -p tcp -s ${r} --dport ${var.health_check_port} -j ACCEPT"],
      local.routing ? local.routing_setup : [],
      [
        "systemctl daemon-reload",
        "systemctl start tailscale.service",
      ],
    )
  })}"
}

resource "google_compute_instance_template" "connector" {
  project      = var.project_id
  name_prefix  = "${var.name_prefix}-ts-"
  machine_type = var.machine_type
  region       = var.region
  labels       = var.labels

  disk {
    source_image = "projects/cos-cloud/global/images/family/cos-stable"
    auto_delete  = true
    boot         = true
    disk_size_gb = 10
  }

  # Tailscale state; see stateful_disk on the instance group.
  disk {
    device_name  = local.state_disk_name
    disk_type    = "pd-balanced"
    disk_size_gb = 10
    auto_delete  = true
    boot         = false
  }

  network_interface {
    network    = var.network
    subnetwork = var.subnetwork
  }

  metadata = {
    user-data              = local.cloud_init
    block-project-ssh-keys = "true"
  }

  service_account {
    email = google_service_account.connector.email
    # The account has no IAM roles; the connectors use it only for ID tokens.
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot = true
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Google's health checkers probe from these ranges.
# https://cloud.google.com/load-balancing/docs/health-check-concepts#ip-ranges
locals {
  health_check_ranges = ["35.191.0.0/16", "130.211.0.0/22"]
}

resource "google_compute_health_check" "connector" {
  project             = var.project_id
  name                = "${var.name_prefix}-ts-health"
  check_interval_sec  = 10
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3

  http_health_check {
    port         = var.health_check_port
    request_path = "/healthz"
  }
}

resource "google_compute_firewall" "health_check" {
  project     = coalesce(var.network_project_id, var.project_id)
  name        = "${var.name_prefix}-ts-health"
  network     = var.network
  description = "Google health checks to the Tailscale connectors' /healthz"
  direction   = "INGRESS"

  source_ranges           = local.health_check_ranges
  target_service_accounts = [google_service_account.connector.email]

  allow {
    protocol = "tcp"
    ports    = [tostring(var.health_check_port)]
  }
}

data "google_compute_zones" "available" {
  project = var.project_id
  region  = var.region
  status  = "UP"
}

locals {
  zones = var.zones != null ? var.zones : slice(sort(data.google_compute_zones.available.names), 0, var.replicas)

  # The first zone's connector updates on its own, and the rest only once it
  # is done, so a rolling update never takes every connector down.
  first_zone  = local.zones[0]
  other_zones = toset(slice(local.zones, 1, length(local.zones)))
}

# One single-VM zonal group per connector. Each connector keeps its state disk
# when its VM is recreated (stateful_disk), which a stateful group can only do
# by recreating the VM in place: no surge, the same instance name. A regional
# group can then only recreate all of its VMs at once (GCP accepts a fixed
# max unavailable of 0 or at least the zone count, and a percentage only from
# 10 VMs), which would leave the service with no host during every update.
resource "google_compute_instance_group_manager" "first" {
  project            = var.project_id
  name               = "${var.name_prefix}-ts-${local.first_zone}"
  zone               = local.first_zone
  base_instance_name = "${var.name_prefix}-ts"
  target_size        = 1

  version {
    instance_template = google_compute_instance_template.connector.id
  }

  stateful_disk {
    device_name = local.state_disk_name
    delete_rule = "ON_PERMANENT_INSTANCE_DELETION"
  }

  auto_healing_policies {
    health_check      = google_compute_health_check.connector.id
    initial_delay_sec = var.autohealing_initial_delay
  }

  update_policy {
    type                  = "PROACTIVE"
    minimal_action        = "REPLACE"
    replacement_method    = "RECREATE"
    max_surge_fixed       = 0
    max_unavailable_fixed = 1
  }

  # Hold the other groups' updates until this one's recreated VM is serving:
  # with autohealing, the group is stable only once the VM passes its health
  # check.
  wait_for_instances        = true
  wait_for_instances_status = "STABLE"
}

resource "google_compute_instance_group_manager" "others" {
  for_each = local.other_zones

  project            = var.project_id
  name               = "${var.name_prefix}-ts-${each.key}"
  zone               = each.key
  base_instance_name = "${var.name_prefix}-ts"
  target_size        = 1

  version {
    instance_template = google_compute_instance_template.connector.id
  }

  stateful_disk {
    device_name = local.state_disk_name
    delete_rule = "ON_PERMANENT_INSTANCE_DELETION"
  }

  auto_healing_policies {
    health_check      = google_compute_health_check.connector.id
    initial_delay_sec = var.autohealing_initial_delay
  }

  update_policy {
    type                  = "PROACTIVE"
    minimal_action        = "REPLACE"
    replacement_method    = "RECREATE"
    max_surge_fixed       = 0
    max_unavailable_fixed = 1
  }

  depends_on = [google_compute_instance_group_manager.first]
}
