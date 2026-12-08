# Tailscale connector (GCP)

Runs Tailscale connectors as a regional managed instance group inside a
VPC. Each connector hosts the Tailscale Service created by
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

The VMs have no public IP and no inbound firewall rules. Tailscale dials
out, so the subnetwork needs outbound internet access (for example Cloud
NAT). Traffic reaches the load balancers from the connectors' own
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
| [google_compute_instance_template.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_instance_template) | resource |
| [google_compute_region_instance_group_manager.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/compute_region_instance_group_manager) | resource |
| [google_service_account.connector](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels applied to connector resources. | `map(string)` | `{}` | no |
| <a name="input_machine_type"></a> [machine\_type](#input\_machine\_type) | Machine type for connector VMs. | `string` | `"e2-small"` | no |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Prefix for resource names. The service account ID is "<name\_prefix>-tailscale", which must fit GCP's 30-character limit, so at most 20 characters. | `string` | n/a | yes |
| <a name="input_network"></a> [network](#input\_network) | Name or self link of the VPC network the connectors join. It needs outbound internet access (for example Cloud NAT). | `string` | n/a | yes |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project to run the connectors in. | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region for the connector instance group. | `string` | n/a | yes |
| <a name="input_replicas"></a> [replicas](#input\_replicas) | Number of connector VMs. Each hosts the service; 2 or more survives a VM or zone loss. | `number` | `2` | no |
| <a name="input_routes"></a> [routes](#input\_routes) | Optional CIDRs the connectors also advertise as subnet routes. Routing needs kernel networking, so the connectors then run with NET\_ADMIN and forward on the host. | `list(string)` | `[]` | no |
| <a name="input_serve_config"></a> [serve\_config](#input\_serve\_config) | Tailscale serve config (JSON) the connectors apply, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_subnetwork"></a> [subnetwork](#input\_subnetwork) | Name or self link of the subnetwork the connectors join. It must be able to reach the Materialize load balancers. | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tailscale tags the connectors advertise. They must match the federated identity's tags. | `list(string)` | n/a | yes |
| <a name="input_tailscale_audience"></a> [tailscale\_audience](#input\_tailscale\_audience) | Audience the connectors request their Google ID tokens for, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_tailscale_client_id"></a> [tailscale\_client\_id](#input\_tailscale\_client\_id) | Federated identity client ID the connectors log in with, from tailscale/modules/service. | `string` | n/a | yes |
| <a name="input_tailscale_image"></a> [tailscale\_image](#input\_tailscale\_image) | Tailscale container image. | `string` | `"ghcr.io/tailscale/tailscale:v1.106.4"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_instance_group"></a> [instance\_group](#output\_instance\_group) | Self link of the connector instance group. |
| <a name="output_oidc_issuer"></a> [oidc\_issuer](#output\_oidc\_issuer) | Issuer of the connectors' ID tokens. Pass it to tailscale/modules/service. |
| <a name="output_oidc_subject"></a> [oidc\_subject](#output\_oidc\_subject) | Subject of the connectors' ID tokens: the service account's unique ID. Pass it to tailscale/modules/service. |
| <a name="output_service_account_email"></a> [service\_account\_email](#output\_service\_account\_email) | Service account the connectors run as. Firewall rules to the Materialize load balancer backends can use it as a source. |
