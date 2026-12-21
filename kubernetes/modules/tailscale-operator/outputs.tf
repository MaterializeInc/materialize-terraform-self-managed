output "namespace" {
  description = "Namespace the operator and its proxies run in."
  value       = local.namespace
}

output "operator_subject" {
  description = "Subject of the operator's Kubernetes service account token. Use it as the subject of the federated identity for workload identity federation."
  value       = "system:serviceaccount:${var.namespace}:operator"
}

output "proxy_pod_labels" {
  description = "Labels on the proxy and connector pods, for example for a PodDisruptionBudget."
  value       = local.proxy_pod_labels
}

output "console_service" {
  description = "The console's Tailscale Service name, with the `svc:` prefix. Null when the console is not published."
  value       = local.publish_console ? "svc:${var.console_service_name}" : null
}

output "sql_service" {
  description = "The pgwire Tailscale Service name, with the `svc:` prefix. Null when pgwire is not published."
  value       = local.publish_sql ? "svc:${var.sql_service_name}" : null
}

output "console_url" {
  description = "Console URL on the tailnet. Null unless console_service_name and tailnet_dns_name are set."
  value       = local.publish_console && var.tailnet_dns_name != null ? "https://${var.console_service_name}.${var.tailnet_dns_name}" : null
}

output "sql_fqdn" {
  description = "MagicDNS name clients use for pgwire. Null unless sql_service_name and tailnet_dns_name are set."
  value       = local.publish_sql && var.tailnet_dns_name != null ? "${var.sql_service_name}.${var.tailnet_dns_name}" : null
}

output "routes" {
  description = "Subnet routes the connectors advertise, if any."
  value       = var.routes
}

output "policy_additions" {
  description = "Entries to merge into the tailnet policy: tagOwners for the operator and proxy tags, autoApprovers that let the proxies host the Tailscale Services and advertise any routes, and (with access_sources) grants to the services and routes."
  value = merge(
    {
      tagOwners = merge(
        { (var.operator_tag) = [] },
        { for t in var.proxy_tags : t => [var.operator_tag] },
      )
    },
    local.proxy_group || local.connector ? {
      autoApprovers = merge(
        # The operator tags the Tailscale Services with the proxy tags too.
        local.proxy_group ? { services = { for t in var.proxy_tags : t => var.proxy_tags } } : {},
        local.connector ? { routes = { for r in var.routes : r => var.proxy_tags } } : {},
      )
    } : {},
    length(var.access_sources) > 0 && (local.proxy_group || local.connector) ? {
      grants = concat(
        local.publish_console ? [{ src = var.access_sources, dst = ["svc:${var.console_service_name}"], ip = local.console_ports }] : [],
        local.publish_sql ? [{ src = var.access_sources, dst = ["svc:${var.sql_service_name}"], ip = local.sql_ports }] : [],
        local.connector ? [{ src = var.access_sources, dst = var.routes, ip = ["*"] }] : [],
      )
    } : {},
  )
}
