# Tailscale connector (GCP)

Runs Tailscale connectors inside a VPC, one VM per zone, each in its own
managed instance group. Each connector hosts the Tailscale Service created by
`tailscale/modules/service`, proxying the console and pgwire to a
Materialize environment's internal load balancers, and can optionally act as
a subnet router as well.

The connectors hold no Tailscale secret. Each VM fetches a Google ID token
for its service account from the metadata server and exchanges it with
Tailscale for a single-use auth key, joining as an ephemeral device with the
connector tags. The service account has no IAM roles.

Without routes, the connectors use userspace networking: the container needs
no extra capabilities and the host forwards nothing. With routes, they use
kernel networking and the host forwards and source-NATs the routed traffic.

Each connector keeps its Tailscale state, including its certificate for the
service name, on a small stateful disk. A rolling update or autohealing
recreates the VM with the same name and the same disk, so the connector
rejoins as the same node and serves with the certificate it already has
instead of ordering another from Let's Encrypt. A rolling update recreates
the first zone's connector and waits for its VM before recreating the
others. Only a new connector, from raising
`replicas` or adding a zone, orders a new certificate.

Each connector serves Tailscale's `/healthz` on `health_check_port`. It
returns 200 once the connector has joined the tailnet. After
`autohealing_initial_delay`, a VM that fails the check for about 30 seconds
is recreated, for example one whose Tailscale container is stuck. A rolling
update also waits for the first zone's connector to pass the check before
recreating the others.

The VMs have no public IP. Their only inbound traffic is Google's health
checks: one VPC firewall rule admits Google's health-check ranges to
`health_check_port` on the connectors' service account, and the same rule
on each VM's host firewall. Nothing else listens on that port. Tailscale
dials out, so the subnetwork needs outbound internet access (for example
Cloud NAT). Traffic reaches the load balancers from the connectors' own
addresses.

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.10 |
| <a name="requirement_google"></a> [google](#requirement\_google) | >= 8.0, < 9 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | >= 8.0, < 9 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_compute_firewall.health_check](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_firewall) | resource |
| [google_compute_health_check.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_health_check) | resource |
| [google_compute_instance_group_manager.first](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance_group_manager) | resource |
| [google_compute_instance_group_manager.others](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance_group_manager) | resource |
| [google_compute_instance_template.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance_template) | resource |
| [google_service_account.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_compute_zones.available](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/compute_zones) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_autohealing_initial_delay"></a> [autohealing\_initial\_delay](#input\_autohealing\_initial\_delay) | Seconds after a VM starts before failed health checks can recreate it. Covers boot, pulling the image and joining the tailnet. | `number` | `300` | no |
| <a name="input_health_check_port"></a> [health\_check\_port](#input\_health\_check\_port) | Port the connectors serve Tailscale's /healthz on, for autohealing. Only Google's health-check ranges are admitted to it. | `number` | `9002` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels applied to connector resources. | `map(string)` | `{}` | no |
| <a name="input_machine_type"></a> [machine\_type](#input\_machine\_type) | Machine type for connector VMs. | `string` | `"e2-small"` | no |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Prefix for resource names. The service account ID is "<name\_prefix>-tailscale", which must fit GCP's 30-character limit, so at most 20 characters. | `string` | n/a | yes |
| <a name="input_network"></a> [network](#input\_network) | Name or self link of the VPC network the connectors join. It needs outbound internet access (for example Cloud NAT). | `string` | n/a | yes |
| <a name="input_network_project_id"></a> [network\_project\_id](#input\_network\_project\_id) | Project that owns the network, for its health-check firewall rule. Null means project\_id; set it for a Shared VPC host project. | `string` | `null` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project to run the connectors in. | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region for the connector instance group. | `string` | n/a | yes |
| <a name="input_replicas"></a> [replicas](#input\_replicas) | Number of connector VMs, each in its own zone, when zones is null. Each hosts the service; 2 or more keeps it up through updates and a VM or zone loss. | `number` | `2` | no |
| <a name="input_routes"></a> [routes](#input\_routes) | Optional CIDRs the connectors also advertise as subnet routes. Routing needs kernel networking, so the connectors then run with NET\_ADMIN and forward on the host. | `list(string)` | `[]` | no |
| <a name="input_serve_config"></a> [serve\_config](#input\_serve\_config) | Tailscale serve config (JSON) the connectors apply, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_subnetwork"></a> [subnetwork](#input\_subnetwork) | Name or self link of the subnetwork the connectors join. It must be able to reach the Materialize load balancers. | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tailscale tags the connectors advertise. They must match the federated identity's tags. | `list(string)` | n/a | yes |
| <a name="input_tailscale_audience"></a> [tailscale\_audience](#input\_tailscale\_audience) | Audience the connectors request their Google ID tokens for, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_tailscale_client_id"></a> [tailscale\_client\_id](#input\_tailscale\_client\_id) | Federated identity client ID the connectors log in with, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_tailscale_image"></a> [tailscale\_image](#input\_tailscale\_image) | Tailscale container image. | `string` | `"ghcr.io/tailscale/tailscale:v1.106.4"` | no |
| <a name="input_zones"></a> [zones](#input\_zones) | Zones to run the connectors in, one connector per zone; the first is updated before the others. Null runs var.replicas connectors in the region's first zones. | `list(string)` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_instance_groups"></a> [instance\_groups](#output\_instance\_groups) | Self links of the connector instance groups, one per zone. |
| <a name="output_oidc_issuer"></a> [oidc\_issuer](#output\_oidc\_issuer) | Issuer of the connectors' ID tokens. Pass it to tailscale/modules/service. |
| <a name="output_oidc_subject"></a> [oidc\_subject](#output\_oidc\_subject) | Subject of the connectors' ID tokens: the service account's unique ID. Pass it to tailscale/modules/service. |
| <a name="output_service_account_email"></a> [service\_account\_email](#output\_service\_account\_email) | Service account the connectors run as. Firewall rules to the Materialize load balancer backends can use it as a source. |
