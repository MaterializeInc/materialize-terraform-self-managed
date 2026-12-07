output "service" {
  description = "The Tailscale Service name, with the `svc:` prefix."
  value       = tailscale_service.this.name
}

output "fqdn" {
  description = "MagicDNS name clients use for the console and pgwire."
  value       = local.fqdn
}

output "console_url" {
  description = "Console URL on the tailnet."
  value       = "https://${local.fqdn}"
}

output "addresses" {
  description = "The service's tailnet addresses."
  value       = tailscale_service.this.addrs
}

output "serve_config" {
  description = "Tailscale serve config (JSON) the connectors apply. Pass it to the connector module."
  value       = jsonencode(local.serve_config)
}

output "client_id" {
  description = "Federated identity client ID, with the attributes connectors log in with: ephemeral, preauthorized devices. Pass it to the connector module."
  value       = "${tailscale_federated_identity.connector.id}?ephemeral=true&preauthorized=true"
}

output "audience" {
  description = "Audience the connectors request their ID tokens for. Pass it to the connector module."
  value       = tailscale_federated_identity.connector.audience
}

output "tags" {
  description = "Tags the connectors advertise. Pass them to the connector module."
  value       = var.tags
}

output "routes" {
  description = "Subnet routes the connectors advertise, if any. Pass them to the connector module."
  value       = var.routes
}

output "policy_additions" {
  description = "Entries to merge into the tailnet policy: tagOwners for the connector tags, autoApprovers for the service and any routes, and (with access_sources) a grant to the service."
  value = merge(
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
