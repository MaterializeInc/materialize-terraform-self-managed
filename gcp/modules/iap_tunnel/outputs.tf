output "dest_group_name" {
  description = "Name of the IAP tunnel destination group, for the `--dest-group` flag."
  value       = google_iap_tunnel_dest_group.this.group_name
}

output "dest_group_id" {
  description = "Full resource ID of the IAP tunnel destination group."
  value       = google_iap_tunnel_dest_group.this.id
}

output "iap_source_range" {
  description = "The range IAP TCP forwarding connects from. The load balancers and every firewall rule or network policy in front of the pods must admit it."
  value       = local.iap_source_range
}

output "tunnel_commands" {
  description = "Commands that open each tunnel on the same local port as the remote one, keyed `sql`, `http` and (with console_address) `console`. Each runs until interrupted."
  value       = local.tunnel_commands
}
