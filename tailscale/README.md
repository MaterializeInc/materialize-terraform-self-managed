# Private access over Tailscale

These modules make a Materialize environment reachable from a
[Tailscale](https://tailscale.com) tailnet, so its load balancers can stay
internal. Clients need nothing beyond being on the tailnet.

| Module | What it does |
| ------ | ------------ |
| [`tailscale/modules/service`](modules/service) | Creates a Tailscale Service for the environment and the identity the connectors join the tailnet with. Works on any cloud. |
| [`gcp/modules/tailscale-connector`](../gcp/modules/tailscale-connector) | Runs the connectors, the VMs that carry traffic between the tailnet and the environment's load balancers. GCP only for now. |

There are two ways for clients to reach the environment. One deployment can
use both.

- **Service name.** Clients use `<service_name>.<tailnet>.ts.net`. The console
  is served over HTTPS with a certificate Tailscale issues, and pgwire is
  forwarded as TCP on the same name. This fits self-managed deployments,
  which have no public DNS names of their own.
- **Subnet routes.** The connectors advertise the load balancers' private
  addresses, and clients use those addresses or any DNS names that resolve to
  them. This fits BYOC, where Materialize already provides DNS names and
  certificates.

## Prerequisites

- A tailnet with MagicDNS and HTTPS certificates enabled.
- Credentials for the
  [Tailscale Terraform provider](https://registry.terraform.io/providers/tailscale/tailscale/latest/docs),
  for example `TAILSCALE_API_KEY`.
- Permission to edit the tailnet policy. The modules never edit it. They
  output the entries to add (`policy_additions`): the connector tag, and
  auto-approval of the connectors as hosts of the service and of any routes.
  The service module reads the policy at plan time and fails, listing the
  entries, if any are missing, so the Terraform credentials also need policy
  read access. Set `check_tailnet_policy = false` on the module to skip the
  check.
- A subnetwork for the connectors that can reach the load balancers and has
  outbound internet access, for example through Cloud NAT. The connectors have
  no public IP. The only inbound traffic they accept is Google's health checks
  on port 9002, which serves Tailscale's `/healthz` and nothing else.

## Who can host the service

The connectors join the tailnet with their service account's Google ID token,
and the tailnet auto-approves them as hosts of the service and of any routes.
So anyone who can get an ID token for that service account can add a host
that receives clients' connections. On GCP that includes anyone who can
create tokens for the service account (`iam.serviceAccounts.getOpenIdToken`,
for example through Service Account Token Creator) and anyone who can start a
VM that runs as it (`iam.serviceAccounts.actAs` plus permission to create
instances), which by default includes project Editors.

Such a host gets its own valid certificate for the service name, so it can
serve a fake console. It can also stand in for Materialize on the SQL port,
where a client that doesn't verify the server's certificate would send it
its password.

To limit this:

- Grant those permissions on the connector service account to as few
  principals as you can, and keep the connectors in a project with few
  Editors.
- Have SQL clients verify the server's certificate. See the connection step
  below.

## Self-managed

This adds Tailscale access to a deployment built from this repository's GCP
modules, such as [`gcp/examples/simple`](../gcp/examples/simple).

1. Keep the load balancers internal (`internal_load_balancer = true`, the
   default in the example), and include the connectors' subnet range in
   `ingress_cidr_blocks`. Traffic reaches the load balancers from the
   connectors' own addresses.

2. Add the two modules to the root that creates the load balancers:

   ```hcl
   provider "tailscale" {}

   module "tailscale_connector" {
     source = "../../modules/tailscale-connector"

     project_id  = var.project_id
     region      = var.region
     name_prefix = var.name_prefix
     network     = module.networking.network_name
     subnetwork  = module.networking.subnets_names[0]

     tailscale_client_id = module.tailscale_service.client_id
     tailscale_audience  = module.tailscale_service.audience
     tags                = module.tailscale_service.tags
     serve_config        = module.tailscale_service.serve_config
   }

   module "tailscale_service" {
     source = "../../../tailscale/modules/service"

     service_name     = "materialize"
     tailnet_dns_name = "tail1234.ts.net"
     console_origin   = "https+insecure://${module.load_balancers.console_load_balancer_ip}:8080"
     sql_target       = "${module.load_balancers.balancerd_load_balancer_ip}:6875"

     # Adds a grant for these users, groups or tags to policy_additions.
     access_sources = ["group:data"]

     issuer  = module.tailscale_connector.oidc_issuer
     subject = module.tailscale_connector.oidc_subject
   }

   output "tailscale_policy_additions" {
     value = module.tailscale_service.policy_additions
   }

   output "tailscale_console_url" {
     value = module.tailscale_service.console_url
   }
   ```

   Add `tailscale/tailscale` (`~> 0.30`) to the root's `required_providers`.

3. Run `terraform plan`. Until the tailnet policy has the module's entries,
   the plan fails and its error lists them. Merge those entries into the
   tailnet policy and plan again.

4. Run `terraform apply`.

5. Connect from a device on the tailnet:

   - Console: open the `tailscale_console_url` output. The first request to
     each connector takes about 30 seconds while it fetches its certificate.
   - SQL:

     ```sh
     psql "host=materialize.tail1234.ts.net port=6875 user=<user> dbname=materialize sslmode=verify-full sslrootcert=<ca.crt>"
     ```

     TLS is end to end between the client and Materialize, so the client sees
     the environment's own certificate, not one from Tailscale. For
     `verify-full` to pass, that certificate has to cover the service name:
     add it to the `materialize-instance` module's
     `balancerd_extra_dns_names`. `sslrootcert` is the CA that issued it,
     which for the default self-signed issuer is the `ca.crt` in balancerd's
     certificate Secret. Avoid `sslmode=require`, which doesn't verify the
     server at all (see [Who can host the service](#who-can-host-the-service)).

Let's Encrypt issues at most 5 certificates per name per week. Each
connector orders one the first time it serves HTTPS and keeps it on its state
disk, so updates and autohealing reuse the certificates the connectors already
have. Adding connectors, by raising `replicas` or adding zones, orders new
ones, so avoid adding more than a few in a week.

## BYOC

In a BYOC stack that uses private access, the environment's load balancers
are private, and Materialize provides DNS names for them with publicly
trusted certificates. Those names resolve to the private addresses, so
clients only need a route to them. You run the connectors yourself, in the
stack's network, from a Terraform root of your own. The root adds its own
resources and changes none that Materialize manages.

1. Collect the inputs:

   - The stack's project, network and subnetwork. The Materialize API returns
     them to organization admins: `GET /api/stack/<name>/outputs`, fields
     `projectId`, `networkName` and `subnetName`.
   - The private addresses of the names clients use: the environment's
     console and SQL names, and the stack's two sign-in names (`ory.` and
     `auth.` under the stack's domain). Look each up with `dig +short <name>`.

2. Create a root that runs the connectors in the stack's network and
   advertises those addresses:

   ```hcl
   provider "google" {
     project = local.project_id
     region  = local.region
   }

   provider "tailscale" {}

   locals {
     project_id   = "<projectId>"
     region       = "<region>"
     network      = "<networkName>"
     subnetwork   = "<subnetName>"
     console_ip   = "<address of the console name>"
     balancerd_ip = "<address of the SQL name>"
     ory_ip       = "<address of the ory. name>"
     auth_ip      = "<address of the auth. name>"
   }

   module "tailscale_service" {
     source = "github.com/MaterializeInc/materialize-terraform-self-managed//tailscale/modules/service?ref=<version>"

     service_name     = "materialize"
     tailnet_dns_name = "tail1234.ts.net"
     console_origin   = "https+insecure://${local.console_ip}:8080"
     sql_target       = "${local.balancerd_ip}:6875"
     routes           = [
       "${local.console_ip}/32",
       "${local.balancerd_ip}/32",
       "${local.ory_ip}/32",
       "${local.auth_ip}/32",
     ]

     issuer  = module.tailscale_connector.oidc_issuer
     subject = module.tailscale_connector.oidc_subject
   }

   module "tailscale_connector" {
     source = "github.com/MaterializeInc/materialize-terraform-self-managed//gcp/modules/tailscale-connector?ref=<version>"

     project_id  = local.project_id
     region      = local.region
     name_prefix = "mz"
     network     = local.network
     subnetwork  = local.subnetwork

     tailscale_client_id = module.tailscale_service.client_id
     tailscale_audience  = module.tailscale_service.audience
     tags                = module.tailscale_service.tags
     serve_config        = module.tailscale_service.serve_config
     routes              = module.tailscale_service.routes
   }

   output "tailscale_policy_additions" {
     value = module.tailscale_service.policy_additions
   }
   ```

3. Run `terraform plan`. Until the tailnet policy has the module's entries,
   the plan fails and its error lists them. Merge them into the policy, add a
   grant that lets your users reach the routed addresses, and plan again.
   Then run `terraform apply`.

4. On each client, accept the routes. Linux clients need
   `tailscale set --accept-routes`. Other platforms accept them by default.

5. Connect with the names Materialize provides, as you would from inside the
   network. Their certificates match, so `sslmode=verify-full` works.

Notes:

- Signing in to the console needs the routes to the `ory.` and `auth.`
  addresses. Without them the console loads but sign-in doesn't complete.
- Clients need a route to anything else they use on the stack's private load
  balancers. Add those addresses to `routes` the same way.
- With routes, the connectors use kernel networking, forward on the host, and
  source-NAT the routed traffic.
- The Tailscale Service name also reaches the environment, but the
  environment's certificate is issued for the Materialize names, so prefer
  those.
