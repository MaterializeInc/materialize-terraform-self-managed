# IAP tunnel for Materialize

Lets named Google principals reach a Materialize instance's private load
balancers from outside the VPC network through
[Identity-Aware Proxy TCP forwarding](https://cloud.google.com/iap/docs/tcp-by-host),
with no VPN and no public address. It is built for SQL clients first. The
console works too, with the limits listed under [Console](#console).

The module adds a network path and nothing else. It reuses the instance's
internal load balancers, their DNS names and the certificates balancerd and
the console already serve. Nothing in this repository uses it by default.

## Usage

```hcl
module "iap_tunnel" {
  source = "github.com/MaterializeInc/materialize-terraform-self-managed//gcp/modules/iap_tunnel?ref=<version>"

  project_id   = var.project_id
  prefix       = "mz"
  region       = var.region
  network_name = module.networking.network_name

  # The names the certificates are issued for, resolving to the internal
  # load balancers inside the VPC network.
  balancerd_address = "sql.mz.example.com"
  console_address   = "console.mz.example.com"

  members = [
    "group:data-team@example.com",
    "serviceAccount:reporting@my-project.iam.gserviceaccount.com",
  ]

  # The load_balancers module's rules admit IAP's range once it is in
  # ingress_cidr_blocks, so this module's rule is not needed.
  create_firewall_rule = false
}

output "iap_tunnel_commands" {
  value = module.iap_tunnel.tunnel_commands
}
```

This creates:

- an IAP tunnel destination group that holds the balancerd address and,
  optionally, the console address,
- a `roles/iap.tunnelResourceAccessor` grant on that group for each entry
  in `members`, optionally under an IAM condition (`access_condition`),
- optionally, a firewall rule that admits IAP's range to the ports on the
  nodes.

Before applying:

- Enable the IAP API, `iap.googleapis.com`, in the project.
- [Admit IAP's range](#admit-iaps-range) to the load balancers.

An address can be an IPv4 address instead of a name, for example
`module.load_balancers.balancerd_load_balancer_ip`. IAP resolves a name
inside the VPC network, not on the client, so the name has to resolve there
to the load balancer's private address. IAP does not tunnel to public
addresses.

## Admit IAP's range

Tunnelled connections arrive from `35.235.240.0/20`. What has to let that
range in depends on how the load balancers were made.

**With this repository's `load_balancers` module**, add the range to
`ingress_cidr_blocks`, or to both `console_ingress_cidr_blocks` and
`balancerd_ingress_cidr_blocks` if you set those, and set
`create_firewall_rule = false` here:

```hcl
module "load_balancers" {
  # ...
  internal            = true
  ingress_cidr_blocks = ["10.0.0.0/8", "35.235.240.0/20"]
}
```

That module uses the list for its own firewall rules and for each Service's
`loadBalancerSourceRanges`, which the nodes enforce themselves. A firewall
rule alone would let the packets reach the node, and the node would drop
them.

**With load balancers made another way**, leave `create_firewall_rule` on
and pass `node_service_account_email`. The rule admits the range to
`sql_port`, `http_port` and `console_port` on the nodes. If the Services set
`loadBalancerSourceRanges`, add the range there as well.

A NetworkPolicy in the instance namespace that limits ingress by address
must admit the range too. The policies the Materialize operator creates
through this repository's `operator` module allow any address.

## Connect

Each user needs the gcloud CLI, signed in as one of `members`. The
`tunnel_commands` output has a ready-made command for each port.

### psql

Open the tunnel with the `sql` entry of `tunnel_commands` and leave it
running:

```sh
gcloud compute start-iap-tunnel sql.mz.example.com 6875 \
  --local-host-port=localhost:6875 \
  --region=us-central1 \
  --network=mz-network \
  --dest-group=mz-materialize \
  --project=my-project
```

Then give libpq the real hostname to verify and the local address to
connect to:

```sh
psql "host=sql.mz.example.com hostaddr=127.0.0.1 port=6875 user=<user> dbname=materialize sslmode=verify-full sslrootcert=system"
```

The tunnel carries bytes, so TLS still runs end to end between the client
and balancerd, and balancerd's certificate is for its own hostname, not for
`localhost`. Connecting to `localhost` with `sslmode=verify-full` fails, as
it should. Do not lower `sslmode` to get past this.

- `host` is the name checked against the certificate. It must be one of the
  names in it (see the `materialize-instance` module's
  `balancerd_extra_dns_names`).
- `hostaddr` is where the connection goes.
- `sslrootcert=system` (libpq 16 and later) trusts the operating system's
  certificate store, which suits a publicly trusted certificate. For a
  private CA, pass its certificate file instead.

### Other drivers and BI tools

Most drivers have no equivalent of `hostaddr`. For those, make the real
hostname resolve to the tunnel on the client machine, by adding a line to
its hosts file:

```
127.0.0.1 sql.mz.example.com
```

Then connect to `sql.mz.example.com` on the local port with full
verification, as if there were no tunnel. The entry shadows the real name
on that machine, so remove it to connect directly again.

The `http` entry of `tunnel_commands` reaches balancerd's HTTP API the same
way, for example with `curl --connect-to` or the hosts entry above.

### Console

Open the tunnel from the `console` entry of `tunnel_commands`, add a hosts
entry for the console's hostname as above, and browse to that hostname on
the local port, for example `https://console.mz.example.com:8080`. Browsing
to `localhost` fails certificate verification when the console serves TLS.

- One tunnel is enough. The browser calls the Materialize HTTP API on the
  console's own origin, and the console pod forwards those calls to
  balancerd inside the cluster.
- Keep the local port the same as the port in the console's real URL, as
  `tunnel_commands` does. With single sign-on, the redirect URL registered
  with the identity provider includes the port. A port below 1024 needs
  elevated privileges to listen on locally.
- The identity provider's own pages are not tunnelled. If it is private
  too, as the Ory stack in this repository can be, the browser needs
  another way to reach it. That is a known gap.
- The hostname and port the console shows for SQL connections are the real
  ones, not the tunnel's.

## Limits

- **Who it suits.** A person at a workstation. It is a poor fit for a hosted
  BI tool or any service that cannot run gcloud next to itself. Give those a
  network path of their own.
- **Traffic.** Google states that TCP forwarding is not intended for bulk
  data transfer and may rate-limit it. A session disconnects after an hour
  of inactivity.
- **Load balancers as targets.** Google's
  [TCP forwarding overview](https://cloud.google.com/iap/docs/tcp-forwarding-overview)
  says the feature "doesn't support load-balanced targets". That page
  describes tunnels to VM instances. Tunnels to an
  [IP address or hostname](https://cloud.google.com/iap/docs/tcp-by-host),
  which is what this module sets up, reached balancerd on a GKE internal
  load balancer in our testing, by address and by DNS name.
- **Pricing.** Google's pricing page lists proxying resources outside
  Google Cloud as a paid Chrome Enterprise Premium feature. Our testing
  inside Google Cloud needed no such subscription, but check Google's
  current terms before a wide rollout.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_access_condition"></a> [access\_condition](#input\_access\_condition) | IAM condition on every grant in members, for example an access level or a time window. The expression is a CEL expression as IAM conditions take it. Null grants access without a condition. | <pre>object({<br/>    title       = string<br/>    expression  = string<br/>    description = optional(string)<br/>  })</pre> | `null` | no |
| <a name="input_balancerd_address"></a> [balancerd\_address](#input\_balancerd\_address) | Private address of the balancerd load balancer that clients tunnel to: an IPv4 address, or a DNS name that resolves to one inside the VPC network. Prefer the name balancerd's certificate is issued for. | `string` | n/a | yes |
| <a name="input_console_address"></a> [console\_address](#input\_console\_address) | Private address of the console load balancer, in the same form as balancerd\_address. Null leaves the console out of the destination group and the outputs. | `string` | `null` | no |
| <a name="input_console_port"></a> [console\_port](#input\_console\_port) | Port the console load balancer serves on. | `number` | `8080` | no |
| <a name="input_create_firewall_rule"></a> [create\_firewall\_rule](#input\_create\_firewall\_rule) | Whether to create a firewall rule that admits IAP's TCP forwarding range, 35.235.240.0/20, to the ports on the nodes. Set it to false when another rule already admits the range, as the load\_balancers module's rules do once the range is in its ingress CIDR blocks. | `bool` | `true` | no |
| <a name="input_dest_group_name"></a> [dest\_group\_name](#input\_dest\_group\_name) | Name of the IAP destination group. Clients pass it to `gcloud compute start-iap-tunnel`. Defaults to `<prefix>-materialize`. IAP allows only 4 to 63 lowercase letters and dashes, so set this if the prefix has digits. | `string` | `null` | no |
| <a name="input_http_port"></a> [http\_port](#input\_http\_port) | Port the balancerd load balancer serves the HTTP API on. | `number` | `6876` | no |
| <a name="input_members"></a> [members](#input\_members) | Principals that may open tunnels, as IAM members: `user:`, `group:`, `serviceAccount:`, `domain:`, or a `principal://` or `principalSet://` federated identity. Each is granted roles/iap.tunnelResourceAccessor on the destination group only. | `list(string)` | n/a | yes |
| <a name="input_network_name"></a> [network\_name](#input\_network\_name) | Name of the VPC network the load balancers are in. Clients pass it to `gcloud compute start-iap-tunnel`, and the firewall rule is created in it. | `string` | n/a | yes |
| <a name="input_node_service_account_email"></a> [node\_service\_account\_email](#input\_node\_service\_account\_email) | The email of the node service account, which the firewall rule targets. Required when create\_firewall\_rule is true. | `string` | `null` | no |
| <a name="input_prefix"></a> [prefix](#input\_prefix) | Prefix to be used for resource names | `string` | n/a | yes |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | The ID of the project that holds the VPC network and the load balancers. | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region of the load balancers. The destination group is created here, and clients pass it to `gcloud compute start-iap-tunnel`. | `string` | n/a | yes |
| <a name="input_sql_port"></a> [sql\_port](#input\_sql\_port) | Port the balancerd load balancer serves pgwire on. | `number` | `6875` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_dest_group_id"></a> [dest\_group\_id](#output\_dest\_group\_id) | Full resource ID of the IAP tunnel destination group. |
| <a name="output_dest_group_name"></a> [dest\_group\_name](#output\_dest\_group\_name) | Name of the IAP tunnel destination group, for the `--dest-group` flag. |
| <a name="output_iap_source_range"></a> [iap\_source\_range](#output\_iap\_source\_range) | The range IAP TCP forwarding connects from. The load balancers and every firewall rule or network policy in front of the pods must admit it. |
| <a name="output_tunnel_commands"></a> [tunnel\_commands](#output\_tunnel\_commands) | Commands that open each tunnel on the same local port as the remote one, keyed `sql`, `http` and (with console\_address) `console`. Each runs until interrupted. |
