## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.10 |
| <a name="requirement_kubectl"></a> [kubectl](#requirement\_kubectl) | 3.0.3 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | >= 2.10.0, < 2.39.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_kubectl"></a> [kubectl](#provider\_kubectl) | 3.0.3 |
| <a name="provider_kubernetes"></a> [kubernetes](#provider\_kubernetes) | >= 2.10.0, < 2.39.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [kubectl_manifest.materialize_instance](https://registry.terraform.io/providers/alekc/kubectl/3.0.3/docs/resources/manifest) | resource |
| [kubernetes_config_map.balancerd_params](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/config_map) | resource |
| [kubernetes_config_map.system_params](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/config_map) | resource |
| [kubernetes_namespace.instance](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/namespace) | resource |
| [kubernetes_network_policy_v1.allow_api_server_egress](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/network_policy_v1) | resource |
| [kubernetes_network_policy_v1.allow_kube_system_egress](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/network_policy_v1) | resource |
| [kubernetes_network_policy_v1.allow_monitoring_ingress](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/network_policy_v1) | resource |
| [kubernetes_network_policy_v1.allow_ory_egress](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/network_policy_v1) | resource |
| [kubernetes_secret.materialize_backend](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret) | resource |
| [kubernetes_resource.materialize_instance](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/data-sources/resource) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_additional_trust_bundle"></a> [additional\_trust\_bundle](#input\_additional\_trust\_bundle) | PEM CA certificates that environmentd and clusterd trust for outbound TLS, in addition to the CAs in their image, for example an OIDC provider or object store with a private or self-signed CA. Set exactly one of config\_map\_key\_ref or secret\_key\_ref, naming a key in a ConfigMap or Secret in the instance namespace; only that key is mounted. Sets spec.additionalTrustBundle. Requires operator and instance v26.54 or later. Changes take effect when the pods restart. Null trusts only the image's CAs. | <pre>object({<br/>    config_map_key_ref = optional(object({<br/>      name = string<br/>      key  = string<br/>    }))<br/>    secret_key_ref = optional(object({<br/>      name = string<br/>      key  = string<br/>    }))<br/>  })</pre> | `null` | no |
| <a name="input_annotations"></a> [annotations](#input\_annotations) | Annotations for the Materialize resource itself. Set `materialize.cloud/last-known-active-generation` to the old resource's `status.activeGeneration` when recreating an instance on existing data, for example after restoring a backup, so that the operator deploys the next generation and not generation 1, which the existing catalog fences out. The operator reads that annotation only when it first creates the resource's status, so it must be set when the resource is created; leaving it set or removing it later has no effect. | `map(string)` | `{}` | no |
| <a name="input_authenticator_kind"></a> [authenticator\_kind](#input\_authenticator\_kind) | Kind of authenticator to use for Materialize instance | `string` | `"None"` | no |
| <a name="input_balancer_cpu_request"></a> [balancer\_cpu\_request](#input\_balancer\_cpu\_request) | CPU request for balancer | `string` | `"100m"` | no |
| <a name="input_balancer_memory_limit"></a> [balancer\_memory\_limit](#input\_balancer\_memory\_limit) | Memory limit for balancer | `string` | `"256Mi"` | no |
| <a name="input_balancer_memory_request"></a> [balancer\_memory\_request](#input\_balancer\_memory\_request) | Memory request for balancer | `string` | `"256Mi"` | no |
| <a name="input_balancerd_external_certificate_secret_name"></a> [balancerd\_external\_certificate\_secret\_name](#input\_balancerd\_external\_certificate\_secret\_name) | Name of an existing Secret in the instance namespace holding the certificate balancerd presents to clients, as `tls.crt` and `tls.key` (a `kubernetes.io/tls` Secret). Replaces the cert-manager Certificate that var.issuer\_ref would otherwise request for balancerd; var.balancerd\_extra\_dns\_names is still passed to the operator. balancerd reloads the certificate when the Secret changes. Requires an operator with MaterializeInc/materialize#41029's `secretName` support. Null uses var.issuer\_ref. | `string` | `null` | no |
| <a name="input_balancerd_extra_dns_names"></a> [balancerd\_extra\_dns\_names](#input\_balancerd\_extra\_dns\_names) | Additional DNS names to include in the balancerd TLS certificate. Useful when balancerd is exposed via an external hostname. | `list(string)` | `[]` | no |
| <a name="input_balancerd_parameters"></a> [balancerd\_parameters](#input\_balancerd\_parameters) | Balancerd dynamic configuration for the Materialize instance, written as config.json to a ConfigMap referenced by spec.balancerdConfigmapName. Values keep their JSON types and must match the setting's type (numbers and bools unquoted), e.g. { balancerd\_max\_connections = 250 }. Requires operator and instance v26.44 or later. Set to null to skip creating the ConfigMap. | `any` | `null` | no |
| <a name="input_console_external_certificate_secret_name"></a> [console\_external\_certificate\_secret\_name](#input\_console\_external\_certificate\_secret\_name) | Name of an existing Secret in the instance namespace holding the certificate the console presents to browsers, as `tls.crt` and `tls.key` (a `kubernetes.io/tls` Secret). Replaces the cert-manager Certificate that var.issuer\_ref would otherwise request for the console. The operator rolls the console when the Secret changes. Requires an operator with MaterializeInc/materialize#41029's `secretName` support. Null uses var.issuer\_ref. | `string` | `null` | no |
| <a name="input_console_extra_dns_names"></a> [console\_extra\_dns\_names](#input\_console\_extra\_dns\_names) | Additional DNS names to include in the console TLS certificate. Useful when the console is exposed via an external hostname (e.g., materialize.internal.example.com). | `list(string)` | `[]` | no |
| <a name="input_cpu_request"></a> [cpu\_request](#input\_cpu\_request) | CPU request for environmentd | `string` | `"1"` | no |
| <a name="input_crd_version"></a> [crd\_version](#input\_crd\_version) | CRD API version to use for the Materialize instance (v1alpha1 or v1). We recommend v1, but default to v1alpha1 for backwards compatibility. We will change this default in an upcoming major release. | `string` | `"v1"` | no |
| <a name="input_create_namespace"></a> [create\_namespace](#input\_create\_namespace) | Whether to create the Kubernetes namespace. Set to false if the namespace already exists. | `bool` | `true` | no |
| <a name="input_enable_network_policies"></a> [enable\_network\_policies](#input\_enable\_network\_policies) | Enable default-deny-ingress network policy for the instance namespace. Helm chart creates specific allow policies. | `bool` | `true` | no |
| <a name="input_enable_rbac"></a> [enable\_rbac](#input\_enable\_rbac) | Enable role-based access control (sets spec.enableRbac on the Materialize CR). Defaults to true for a secure-by-default posture. When false, the operator launches environmentd with enable\_rbac\_checks=false and privilege checks are not enforced. | `bool` | `true` | no |
| <a name="input_environment_id"></a> [environment\_id](#input\_environment\_id) | UUID for the instance's spec.environmentId, which locates its catalog in the persist backend. Null lets the operator take it from the license key, or generate a random one when the key carries none. Set it to recreate an instance on existing data, for example in a new cluster or region, to the value the old instance runs with (`kubectl get materialize <name> -n <namespace> -o jsonpath='{.spec.environmentId}'`); a different UUID boots an empty environment next to that data. It must match the license key's environment ID when the key carries one. Never change it on a running instance. | `string` | `null` | no |
| <a name="input_environmentd_extra_args"></a> [environmentd\_extra\_args](#input\_environmentd\_extra\_args) | Extra command line arguments for environmentd | `list(string)` | `[]` | no |
| <a name="input_environmentd_extra_env"></a> [environmentd\_extra\_env](#input\_environmentd\_extra\_env) | Extra environment variables for environmentd | <pre>list(object({<br/>    name  = string<br/>    value = string<br/>  }))</pre> | `[]` | no |
| <a name="input_environmentd_image_repository"></a> [environmentd\_image\_repository](#input\_environmentd\_image\_repository) | Image repository for environmentd, without a tag. Override this to pull<br/>Materialize images from a mirror or pull-through cache instead of Docker Hub,<br/>for example "myregistry.example.com/materialize/environmentd".<br/><br/>The operator derives the clusterd, balancerd, and console image references<br/>from this one by reusing everything before the final "/", so overriding this<br/>redirects those images as well. The mirror must therefore host all four<br/>images as siblings under one path; the final path segment is the only part<br/>that varies.<br/><br/>Note that the console image tag is not derived from environmentd\_version. It<br/>follows the operator image tag, so a mirror must also stock the console image<br/>at the operator's version. | `string` | `"materialize/environmentd"` | no |
| <a name="input_environmentd_liveness_probe"></a> [environmentd\_liveness\_probe](#input\_environmentd\_liveness\_probe) | Overrides for the environmentd liveness probe (sets spec.environmentdLivenessProbe), e.g. { failureThreshold = 60 }. Same semantics as environmentd\_readiness\_probe. | `any` | `null` | no |
| <a name="input_environmentd_readiness_probe"></a> [environmentd\_readiness\_probe](#input\_environmentd\_readiness\_probe) | Overrides for the environmentd readiness probe, as a Kubernetes Probe object in camelCase (sets spec.environmentdReadinessProbe), e.g. { periodSeconds = 5 }. Only the fields set here change: the rest, including the operator's TCP check against the SQL port, are kept from the operator default. Setting a handler (exec, grpc, httpGet or tcpSocket) replaces the default handler. On the v1 CRD, changing this triggers a rollout. Requires operator and instance v26.49 or later. Set to null to use the operator default. | `any` | `null` | no |
| <a name="input_environmentd_startup_probe"></a> [environmentd\_startup\_probe](#input\_environmentd\_startup\_probe) | Startup probe for environmentd (sets spec.environmentdStartupProbe), e.g. { failureThreshold = 360 }. Same semantics as environmentd\_readiness\_probe, except that there is no startup probe unless this or the operator default sets one. | `any` | `null` | no |
| <a name="input_environmentd_version"></a> [environmentd\_version](#input\_environmentd\_version) | Version of environmentd to use | `string` | `"v26.54.0"` | no |
| <a name="input_external_login_password_mz_system"></a> [external\_login\_password\_mz\_system](#input\_external\_login\_password\_mz\_system) | Password for external login to mz\_system. Must be set if authenticator\_kind is 'Password', 'Sasl', or 'Oidc'. | `string` | `null` | no |
| <a name="input_force_rollout"></a> [force\_rollout](#input\_force\_rollout) | UUID to force a rollout | `string` | `"00000000-0000-0000-0000-000000000001"` | no |
| <a name="input_instance_name"></a> [instance\_name](#input\_instance\_name) | Name of the Materialize instance | `string` | n/a | yes |
| <a name="input_instance_namespace"></a> [instance\_namespace](#input\_instance\_namespace) | Kubernetes namespace for the instance. | `string` | n/a | yes |
| <a name="input_internal_issuer_ref"></a> [internal\_issuer\_ref](#input\_internal\_issuer\_ref) | Optional override for the issuer used to sign cluster-internal mTLS certs (those with *.cluster.local SANs). Required when var.issuer\_ref points at a public ACME issuer such as Let's Encrypt, since public CAs cannot sign cluster.local. When this is set, the short cluster service names ('balancerd', 'console') are also stripped from the external cert SANs because public ACME issuers reject single-label domains. When null, var.issuer\_ref is used for both internal and external certs. | <pre>object({<br/>    name = string<br/>    kind = string<br/>  })</pre> | `null` | no |
| <a name="input_issuer_ref"></a> [issuer\_ref](#input\_issuer\_ref) | Default cert-manager (Cluster)Issuer used for the instance's TLS certificates. Used for both the external (browser-facing) certs and the internal mTLS certs unless overridden by var.internal\_issuer\_ref. | <pre>object({<br/>    name = string<br/>    kind = string<br/>  })</pre> | `null` | no |
| <a name="input_license_key"></a> [license\_key](#input\_license\_key) | Materialize license key | `string` | `null` | no |
| <a name="input_memory_limit"></a> [memory\_limit](#input\_memory\_limit) | Memory limit for environmentd | `string` | `"4Gi"` | no |
| <a name="input_memory_request"></a> [memory\_request](#input\_memory\_request) | Memory request for environmentd | `string` | `"4095Mi"` | no |
| <a name="input_metadata_backend_url"></a> [metadata\_backend\_url](#input\_metadata\_backend\_url) | PostgreSQL connection URL for metadata backend | `string` | n/a | yes |
| <a name="input_monitoring_namespace"></a> [monitoring\_namespace](#input\_monitoring\_namespace) | Namespace where monitoring resources (Prometheus) are installed. Used for network policy to allow metrics scraping. | `string` | `"monitoring"` | no |
| <a name="input_namespace_labels"></a> [namespace\_labels](#input\_namespace\_labels) | Extra labels for the namespace, for example to match ory-stack's materialize\_namespace\_labels. Only applies when create\_namespace is true. | `map(string)` | `{}` | no |
| <a name="input_ory_namespace"></a> [ory\_namespace](#input\_ory\_namespace) | Namespace of the Ory stack. When set, creates a NetworkPolicy allowing pods in this instance's namespace to reach Hydra's public port (4444) and the ory-stack single-domain proxy (8443) in that namespace, for OIDC discovery and the JWKS. Set to null for non-enterprise deployments. | `string` | `null` | no |
| <a name="input_persist_backend_url"></a> [persist\_backend\_url](#input\_persist\_backend\_url) | S3 connection URL for persist backend | `string` | n/a | yes |
| <a name="input_pod_labels"></a> [pod\_labels](#input\_pod\_labels) | Labels for the materialize instance pod | `map(string)` | `{}` | no |
| <a name="input_pod_security_enforce"></a> [pod\_security\_enforce](#input\_pod\_security\_enforce) | Enforce the restricted Pod Security Standard on the instance namespace, so Kubernetes rejects pods that don't meet it. The namespace always warns and audits against restricted. Only applies when create\_namespace is true. | `bool` | `true` | no |
| <a name="input_request_rollout"></a> [request\_rollout](#input\_request\_rollout) | UUID to request a rollout (v1alpha1 only, ignored for v1) | `string` | `"00000000-0000-0000-0000-000000000001"` | no |
| <a name="input_rollout_strategy"></a> [rollout\_strategy](#input\_rollout\_strategy) | Strategy to use for rollouts | `string` | `"WaitUntilReady"` | no |
| <a name="input_service_account_annotations"></a> [service\_account\_annotations](#input\_service\_account\_annotations) | Annotations for the service account associated with the materialize instance. Useful for IAM roles assigned to the service account. | `map(string)` | `{}` | no |
| <a name="input_system_parameters"></a> [system\_parameters](#input\_system\_parameters) | System parameters to configure for the Materialize instance. These are passed via a ConfigMap. Common parameters include max\_connections, allowed\_cluster\_replica\_sizes, max\_clusters, max\_sources, max\_sinks. Set to null to skip creating the ConfigMap. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_instance_name"></a> [instance\_name](#output\_instance\_name) | Name of the Materialize instance |
| <a name="output_instance_namespace"></a> [instance\_namespace](#output\_instance\_namespace) | Namespace of the Materialize instance |
| <a name="output_instance_resource_id"></a> [instance\_resource\_id](#output\_instance\_resource\_id) | Resource ID of the Materialize instance |
| <a name="output_metadata_backend_url"></a> [metadata\_backend\_url](#output\_metadata\_backend\_url) | Metadata backend URL used by the Materialize instance |
| <a name="output_persist_backend_url"></a> [persist\_backend\_url](#output\_persist\_backend\_url) | Persist backend URL used by the Materialize instance |
