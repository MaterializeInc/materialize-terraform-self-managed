output "instance_groups" {
  description = "Self links of the connector instance groups, one per zone."
  value = concat(
    [google_compute_instance_group_manager.first.instance_group],
    [for g in google_compute_instance_group_manager.others : g.instance_group],
  )
}

output "service_account_email" {
  description = "Service account the connectors run as. Firewall rules to the Materialize load balancer backends can use it as a source."
  value       = google_service_account.connector.email
}

output "oidc_issuer" {
  description = "Issuer of the connectors' ID tokens. Pass it to tailscale/modules/service."
  value       = "https://accounts.google.com"
}

output "oidc_subject" {
  description = "Subject of the connectors' ID tokens: the service account's unique ID. Pass it to tailscale/modules/service."
  value       = google_service_account.connector.unique_id
}
