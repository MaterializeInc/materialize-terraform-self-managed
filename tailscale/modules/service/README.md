# Tailscale Service for Materialize

Publishes a Materialize environment on a tailnet as a Tailscale Service:
the console over HTTPS at `<service_name>.<tailnet_dns_name>` with a
certificate Tailscale issues, and pgwire as TCP on the same name. Pair it
with a cloud module that runs the connectors hosting the service, such as
`gcp/modules/tailscale-connector`.

A service keeps its name and addresses however often the connectors behind
it are replaced, and several connectors can host it at once. Clients need
nothing beyond being on the tailnet with a grant to the service.

The module creates:

- the Tailscale Service,
- a federated identity (workload identity federation) that trusts one cloud
  identity, so connectors join with their cloud ID token instead of a stored
  auth key, and
- the serve config the connectors apply (`serve_config` output).

It does not change the tailnet policy, which the tailnet owner manages.
Before applying it, merge the `policy_additions` output into the policy: it
defines the connector tags and auto-approves them as hosts of the service
(and of any routes), so replaced connectors serve without anyone approving
them. The tailnet must also have HTTPS certificates enabled.

The module reads the policy at plan time and stops before creating anything
if those entries are missing, naming what to add. Reading the policy needs
an API key or OAuth client with policy read access; set
`check_tailnet_policy = false` to skip the check.

Each connector fetches its own Let's Encrypt certificate for the service
name the first time it serves HTTPS, which takes about 30 seconds, and
keeps it with the rest of its Tailscale state. Let's Encrypt issues at
most 5 certificates for the same name per week. The GCP connector module
keeps that state on a disk that survives rolling updates and autohealing,
so only new connectors order certificates. A connector module that loses
its state on replacement would order one per connector per update, and
after 5 in a week new connectors couldn't serve the console until the
limit reset. pgwire is not affected.

## Usage

On GCP, with the connectors in the same VPC as the environment's internal
load balancers:

```hcl
module "tailscale_connector" {
  source = "../../gcp/modules/tailscale-connector"

  project_id  = var.project_id
  region      = var.region
  name_prefix = "mz"
  network     = module.networking.network_name
  subnetwork  = module.networking.subnets_names[0]

  tailscale_client_id = module.tailscale_service.client_id
  tailscale_audience  = module.tailscale_service.audience
  tags                = module.tailscale_service.tags
  serve_config        = module.tailscale_service.serve_config
}

module "tailscale_service" {
  source = "../../tailscale/modules/service"

  service_name     = "materialize"
  tailnet_dns_name = "tail1234.ts.net"
  console_origin   = "https+insecure://${module.load_balancers.console_load_balancer_ip}:8080"
  sql_target       = "${module.load_balancers.balancerd_load_balancer_ip}:6875"

  issuer  = module.tailscale_connector.oidc_issuer
  subject = module.tailscale_connector.oidc_subject
}
```

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.10 |
| <a name="requirement_tailscale"></a> [tailscale](#requirement\_tailscale) | ~> 0.30 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_tailscale"></a> [tailscale](#provider\_tailscale) | ~> 0.30 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [tailscale_federated_identity.connector](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs/resources/federated_identity) | resource |
| [tailscale_service.this](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs/resources/service) | resource |
| [terraform_data.policy_check](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [tailscale_acl.current](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs/data-sources/acl) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_access_sources"></a> [access\_sources](#input\_access\_sources) | Tailnet sources (users, groups, tags) to grant access to the service in the policy\_additions output. Empty adds no grant. | `list(string)` | `[]` | no |
| <a name="input_check_tailnet_policy"></a> [check\_tailnet\_policy](#input\_check\_tailnet\_policy) | Read the tailnet policy at plan time and fail if it lacks the policy\_additions entries for the tags, the service and any routes. Needs policy read access; set false to skip. | `bool` | `true` | no |
| <a name="input_console_origin"></a> [console\_origin](#input\_console\_origin) | URL the service proxies the console to, for example https+insecure://10.0.0.10:8080. `https+insecure` skips verifying the console's certificate, which is from the cluster's self-signed issuer by default. | `string` | n/a | yes |
| <a name="input_custom_claim_rules"></a> [custom\_claim\_rules](#input\_custom\_claim\_rules) | Extra claims the ID tokens must match, as claim name to pattern. | `map(string)` | `{}` | no |
| <a name="input_issuer"></a> [issuer](#input\_issuer) | OIDC issuer of the connectors' cloud identity. For GCP: https://accounts.google.com. | `string` | n/a | yes |
| <a name="input_routes"></a> [routes](#input\_routes) | Optional CIDRs the connectors also advertise as subnet routes, for clients that need the private addresses rather than the service. | `list(string)` | `[]` | no |
| <a name="input_service_name"></a> [service\_name](#input\_service\_name) | Name of the Tailscale Service, without the `svc:` prefix. Clients reach the environment at <service\_name>.<tailnet\_dns\_name>. | `string` | n/a | yes |
| <a name="input_sql_port"></a> [sql\_port](#input\_sql\_port) | Port the service exposes pgwire on. | `number` | `6875` | no |
| <a name="input_sql_target"></a> [sql\_target](#input\_sql\_target) | host:port the service forwards pgwire to, for example 10.0.0.11:6875. TLS stays end to end between the client and balancerd. Null to not expose pgwire. | `string` | `null` | no |
| <a name="input_subject"></a> [subject](#input\_subject) | Expected `sub` claim of the connectors' ID tokens. For GCP: the service account's unique ID. | `string` | n/a | yes |
| <a name="input_tag_owners"></a> [tag\_owners](#input\_tag\_owners) | Owners of var.tags, used in the policy\_additions output. | `list(string)` | <pre>[<br/>  "autogroup:admin"<br/>]</pre> | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags the connectors join the tailnet with. Each must be defined in the tailnet policy's tagOwners before this module is applied. | `list(string)` | <pre>[<br/>  "tag:materialize-connector"<br/>]</pre> | no |
| <a name="input_tailnet_dns_name"></a> [tailnet\_dns\_name](#input\_tailnet\_dns\_name) | The tailnet's MagicDNS name, for example tail1234.ts.net. | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_addresses"></a> [addresses](#output\_addresses) | The service's tailnet addresses. |
| <a name="output_audience"></a> [audience](#output\_audience) | Audience the connectors request their ID tokens for. Pass it to the connector module. |
| <a name="output_client_id"></a> [client\_id](#output\_client\_id) | Federated identity client ID, with the attributes connectors log in with: ephemeral, preauthorized devices. Pass it to the connector module. |
| <a name="output_console_url"></a> [console\_url](#output\_console\_url) | Console URL on the tailnet. |
| <a name="output_fqdn"></a> [fqdn](#output\_fqdn) | MagicDNS name clients use for the console and pgwire. |
| <a name="output_policy_additions"></a> [policy\_additions](#output\_policy\_additions) | Entries to merge into the tailnet policy: tagOwners for the connector tags, autoApprovers for the service and any routes, and (with access\_sources) a grant to the service. |
| <a name="output_routes"></a> [routes](#output\_routes) | Subnet routes the connectors advertise, if any. Pass them to the connector module. |
| <a name="output_serve_config"></a> [serve\_config](#output\_serve\_config) | Tailscale serve config (JSON) the connectors apply. Pass it to the connector module. |
| <a name="output_service"></a> [service](#output\_service) | The Tailscale Service name, with the `svc:` prefix. |
| <a name="output_tags"></a> [tags](#output\_tags) | Tags the connectors advertise. Pass them to the connector module. |
