# Tailscale operator for Materialize

Installs the [Tailscale Kubernetes operator](https://tailscale.com/docs/kubernetes-operator)
and declares what a Materialize environment needs to be reachable from a
tailnet, so its load balancers can stay internal or be dropped. The proxies
run as pods in the cluster, so the module works the same on EKS, AKS and
GKE.

It covers two ways for clients to reach the environment. One deployment can
use both.

- **Service names** (`console_service_name`, `sql_service_name`). A
  ProxyGroup of proxy pods hosts two Tailscale Services: the console over
  HTTPS at `<console_service_name>.<tailnet>` with a certificate the
  replicas share, and pgwire as TCP at `<sql_service_name>.<tailnet>` with
  TLS end to end to balancerd. This fits self-managed deployments.
- **Subnet routes** (`routes`). A Connector advertises private addresses,
  and clients use those addresses or DNS names that resolve to them. This
  fits environments that already have DNS names and certificates for
  private load balancers.

The module does not change the tailnet policy. Merge its `policy_additions`
output into the policy before applying. The tailnet needs MagicDNS, and
HTTPS certificates for the console.

Nothing in this repository uses the module by default. See
[Private access over Tailscale](../../../README.md#private-access-over-tailscale)
for how it compares with running connectors on VMs.

## Operator credentials

The operator can authenticate with
[workload identity federation](https://tailscale.com/docs/kubernetes-operator/manage-and-configure/workload-identity-federation):
Tailscale trusts the cluster's service account token issuer, and no secret
is stored. Create a federated identity whose issuer is the cluster's OIDC
issuer and whose subject is this module's `operator_subject` output, then
pass its client ID and audience. Tailscale has to be able to fetch the
issuer's keys from the internet. EKS, AKS (with the OIDC issuer enabled)
and GKE publish them at a public URL.

```hcl
resource "tailscale_federated_identity" "operator" {
  description = "Tailscale operator"
  scopes      = ["auth_keys", "devices:core", "services"]
  tags        = ["tag:k8s-operator"]
  issuer      = "<the cluster's OIDC issuer URL>"
  subject     = "system:serviceaccount:tailscale:operator"
}

module "tailscale_operator" {
  source = "../../../kubernetes/modules/tailscale-operator"

  oauth_client_id = tailscale_federated_identity.operator.id
  oauth_audience  = tailscale_federated_identity.operator.audience

  instance_namespace   = module.materialize_instance.instance_namespace
  instance_resource_id = module.materialize_instance.instance_resource_id
  console_service_name = "materialize"
  sql_service_name     = "materialize-sql"
  tailnet_dns_name     = "tail1234.ts.net"

  # Adds a grant for these users, groups or tags to policy_additions.
  access_sources = ["group:data"]
}

output "tailscale_policy_additions" {
  value = module.tailscale_operator.policy_additions
}
```

For `sslmode=verify-full`, balancerd's certificate has to include the
pgwire name. Add it to the `materialize-instance` module's
`balancerd_extra_dns_names` only if the instance's issuer is a private CA.
A public ACME issuer, such as the Let's Encrypt cluster issuer, can't
validate a tailnet name, so the whole certificate would fail to issue,
including the names that worked before. With a public issuer, leave the
certificate alone and have clients verify one of its existing names:
libpq takes the certificate's name in `host` and the tailnet address in
`hostaddr`. If the console signs users in through an identity provider,
register the console URL with it as well.

To advertise routes instead of, or as well as, the service names:

```hcl
module "tailscale_operator" {
  source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/tailscale-operator?ref=<version>"

  oauth_client_id = "<client ID>"
  oauth_audience  = "<audience>"

  # The private addresses of the console, SQL and sign-in names.
  routes = ["10.0.0.10/32", "10.0.0.11/32", "10.0.0.12/32", "10.0.0.13/32"]
}
```

Linux clients need `tailscale set --accept-routes`.

## More than one instance in a cluster

The operator is one per cluster. For each further instance, call the module
again with `install_operator = false` and its own `name_prefix`, since the
ProxyClass, ProxyGroup and Connector are cluster-wide. Make that call depend
on the one that installs the operator, so its resources are created after
the operator and destroyed before it.

```hcl
module "tailscale_second_instance" {
  source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/tailscale-operator?ref=<version>"

  install_operator = false
  name_prefix      = "analytics"

  instance_namespace   = module.analytics_instance.instance_namespace
  instance_resource_id = module.analytics_instance.instance_resource_id
  console_service_name = "analytics"
  sql_service_name     = "analytics-sql"

  depends_on = [module.tailscale_operator]
}
```

## Things to know

- The proxy and connector pods run privileged, so the cluster must allow
  privileged pods. GKE Autopilot and EKS Fargate don't.
- Tailscale documents that with Cilium replacing kube-proxy, pgwire and
  routes to Service addresses need Cilium's socket load balancer limited to
  the host namespace (`socketLB.hostNamespaceOnly`). The console is not
  affected. Whether GKE Dataplane V2, where that setting can't be changed,
  is affected is not established. Test pgwire and routes before relying on
  them there.
- Each new console name costs one Let's Encrypt certificate, which the
  replicas share. The first connection waits for it and can time out.
- The console and pgwire have different names, because the operator makes
  one Tailscale Service per Ingress or Service.
- The names and tags of Tailscale Services and devices can't be changed in
  place. Changing them replaces the Kubernetes objects.

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.10 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | ~> 2.0 |
| <a name="requirement_kubectl"></a> [kubectl](#requirement\_kubectl) | 3.0.3 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | ~> 2.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_helm"></a> [helm](#provider\_helm) | ~> 2.0 |
| <a name="provider_kubectl"></a> [kubectl](#provider\_kubectl) | 3.0.3 |
| <a name="provider_kubernetes"></a> [kubernetes](#provider\_kubernetes) | ~> 2.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [helm_release.operator](https://registry.terraform.io/providers/hashicorp/helm/latest/docs/resources/release) | resource |
| [kubectl_manifest.connector](https://registry.terraform.io/providers/alekc/kubectl/3.0.3/docs/resources/manifest) | resource |
| [kubectl_manifest.proxy_class](https://registry.terraform.io/providers/alekc/kubectl/3.0.3/docs/resources/manifest) | resource |
| [kubectl_manifest.proxy_group](https://registry.terraform.io/providers/alekc/kubectl/3.0.3/docs/resources/manifest) | resource |
| [kubernetes_ingress_v1.console](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/ingress_v1) | resource |
| [kubernetes_namespace.this](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/namespace) | resource |
| [kubernetes_network_policy_v1.allow_proxies](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/network_policy_v1) | resource |
| [kubernetes_service_v1.console](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/service_v1) | resource |
| [kubernetes_service_v1.sql](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/service_v1) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_access_sources"></a> [access\_sources](#input\_access\_sources) | Tailnet sources (users, groups, tags) to grant access to the Tailscale Services and routes in the policy\_additions output. Empty adds no grant. | `list(string)` | `[]` | no |
| <a name="input_chart_version"></a> [chart\_version](#input\_chart\_version) | Version of the tailscale-operator Helm chart. The module needs 1.106 or later. | `string` | `"1.106.4"` | no |
| <a name="input_console_backend_tls"></a> [console\_backend\_tls](#input\_console\_backend\_tls) | Whether the console pods serve TLS, which they do when the instance has an issuer. The proxies then connect to them over HTTPS without verifying the certificate. | `bool` | `true` | no |
| <a name="input_console_service_name"></a> [console\_service\_name](#input\_console\_service\_name) | Name of the Tailscale Service for the console, without the `svc:` prefix. Clients open https://<console\_service\_name>.<tailnet>. Null to not publish the console. | `string` | `null` | no |
| <a name="input_create_namespace"></a> [create\_namespace](#input\_create\_namespace) | Whether to create var.namespace. Ignored when install\_operator is false. The proxies run privileged, so the module labels a namespace it creates with the `privileged` Pod Security level. | `bool` | `true` | no |
| <a name="input_create_network_policy"></a> [create\_network\_policy](#input\_create\_network\_policy) | Whether to add a NetworkPolicy in the instance namespace that lets pods in var.namespace reach the console and balancerd pods. Needed when the instance namespace denies ingress by default. | `bool` | `true` | no |
| <a name="input_install_operator"></a> [install\_operator](#input\_install\_operator) | Whether to install the operator. The operator is one per cluster, so for a second Materialize instance in the same cluster, call the module again with this false and a different name\_prefix, and make that call depend on the one that installs the operator. | `bool` | `true` | no |
| <a name="input_install_timeout"></a> [install\_timeout](#input\_install\_timeout) | Timeout for installing the tailscale-operator Helm chart, in seconds. | `number` | `300` | no |
| <a name="input_instance_namespace"></a> [instance\_namespace](#input\_instance\_namespace) | Namespace of the Materialize instance. Required when console\_service\_name or sql\_service\_name is set. | `string` | `null` | no |
| <a name="input_instance_resource_id"></a> [instance\_resource\_id](#input\_instance\_resource\_id) | The Materialize instance's resource ID (the materialize-instance module's instance\_resource\_id output), which selects its console and balancerd pods. Required when console\_service\_name or sql\_service\_name is set. | `string` | `null` | no |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Prefix for the names of the ProxyClass, ProxyGroup, Connector and Kubernetes Services the module creates. The ProxyClass, ProxyGroup and Connector are cluster-wide, so each call of the module in a cluster needs its own prefix. | `string` | `"materialize"` | no |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | Namespace the Tailscale operator and its proxies run in. With install\_operator false, the namespace the existing operator runs in. | `string` | `"tailscale"` | no |
| <a name="input_node_selector"></a> [node\_selector](#input\_node\_selector) | Node selector for the operator and the proxy pods. | `map(string)` | `{}` | no |
| <a name="input_oauth_audience"></a> [oauth\_audience](#input\_oauth\_audience) | Audience of the federated identity, for workload identity federation. The operator then authenticates with its Kubernetes service account token and no secret is stored. Set this or oauth\_client\_secret, not both. | `string` | `null` | no |
| <a name="input_oauth_client_id"></a> [oauth\_client\_id](#input\_oauth\_client\_id) | Client ID the operator authenticates to Tailscale with: a federated identity's (with oauth\_audience) or an OAuth client's (with oauth\_client\_secret). It needs write access to the Services, Devices Core and Auth Keys scopes, and var.operator\_tag. Required when install\_operator is true. | `string` | `null` | no |
| <a name="input_oauth_client_secret"></a> [oauth\_client\_secret](#input\_oauth\_client\_secret) | Secret of the OAuth client. The chart stores it in a Kubernetes Secret, and it is in the Terraform state. Prefer oauth\_audience. Set this or oauth\_audience, not both. | `string` | `null` | no |
| <a name="input_operator_hostname"></a> [operator\_hostname](#input\_operator\_hostname) | Tailnet hostname of the operator's own device. | `string` | `"tailscale-operator"` | no |
| <a name="input_operator_tag"></a> [operator\_tag](#input\_operator\_tag) | Tag of the operator's device. It must be the tag on the operator's credentials, and it must own var.proxy\_tags in the tailnet policy. | `string` | `"tag:k8s-operator"` | no |
| <a name="input_proxy_tags"></a> [proxy\_tags](#input\_proxy\_tags) | Tags of the proxies, the connectors and the Tailscale Services the operator creates. Tags can't be changed on devices that already exist. | `list(string)` | <pre>[<br/>  "tag:k8s"<br/>]</pre> | no |
| <a name="input_replicas"></a> [replicas](#input\_replicas) | Number of proxy pods in the ProxyGroup, and of connector pods when var.routes is set. | `number` | `2` | no |
| <a name="input_routes"></a> [routes](#input\_routes) | CIDRs to advertise to the tailnet as subnet routes, for clients that use the environment's private addresses or DNS names that resolve to them. Not empty creates a Connector. | `list(string)` | `[]` | no |
| <a name="input_share_acme_account"></a> [share\_acme\_account](#input\_share\_acme\_account) | Whether the proxies share one Let's Encrypt account, kept in a Secret in var.namespace, so that certificate renewals stay exempt from Let's Encrypt's rate limits when pods are replaced. | `bool` | `true` | no |
| <a name="input_sql_port"></a> [sql\_port](#input\_sql\_port) | Port the Tailscale Service exposes pgwire on. It forwards to balancerd's port 6875. | `number` | `6875` | no |
| <a name="input_sql_service_name"></a> [sql\_service\_name](#input\_sql\_service\_name) | Name of the Tailscale Service for pgwire, without the `svc:` prefix. It must differ from console\_service\_name. Clients connect to <sql\_service\_name>.<tailnet> on var.sql\_port. Null to not publish pgwire. | `string` | `null` | no |
| <a name="input_tailnet_dns_name"></a> [tailnet\_dns\_name](#input\_tailnet\_dns\_name) | The tailnet's MagicDNS name, for example tail1234.ts.net. Only used to build the console\_url and fqdn outputs. | `string` | `null` | no |
| <a name="input_tolerations"></a> [tolerations](#input\_tolerations) | Tolerations for the operator and the proxy pods. | <pre>list(object({<br/>    key      = string<br/>    value    = optional(string)<br/>    operator = optional(string, "Equal")<br/>    effect   = string<br/>  }))</pre> | `[]` | no |
| <a name="input_use_letsencrypt_staging"></a> [use\_letsencrypt\_staging](#input\_use\_letsencrypt\_staging) | Use Let's Encrypt's staging environment, whose certificates clients don't trust. For testing without spending rate limit budget. | `bool` | `false` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_console_service"></a> [console\_service](#output\_console\_service) | The console's Tailscale Service name, with the `svc:` prefix. Null when the console is not published. |
| <a name="output_console_url"></a> [console\_url](#output\_console\_url) | Console URL on the tailnet. Null unless console\_service\_name and tailnet\_dns\_name are set. |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Namespace the operator and its proxies run in. |
| <a name="output_operator_subject"></a> [operator\_subject](#output\_operator\_subject) | Subject of the operator's Kubernetes service account token. Use it as the subject of the federated identity for workload identity federation. |
| <a name="output_policy_additions"></a> [policy\_additions](#output\_policy\_additions) | Entries to merge into the tailnet policy: tagOwners for the operator and proxy tags, autoApprovers that let the proxies host the Tailscale Services and advertise any routes, and (with access\_sources) grants to the services and routes. |
| <a name="output_proxy_pod_labels"></a> [proxy\_pod\_labels](#output\_proxy\_pod\_labels) | Labels on the proxy and connector pods, for example for a PodDisruptionBudget. |
| <a name="output_routes"></a> [routes](#output\_routes) | Subnet routes the connectors advertise, if any. |
| <a name="output_sql_fqdn"></a> [sql\_fqdn](#output\_sql\_fqdn) | MagicDNS name clients use for pgwire. Null unless sql\_service\_name and tailnet\_dns\_name are set. |
| <a name="output_sql_service"></a> [sql\_service](#output\_sql\_service) | The pgwire Tailscale Service name, with the `svc:` prefix. Null when pgwire is not published. |
