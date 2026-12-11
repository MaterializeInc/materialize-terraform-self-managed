# Materialize Self-Managed Terraform Modules

---

## About Materialize

Materialize is a real-time data integration platform that creates and continually updates consistent views of transactional data from across your organization. Its SQL interface democratizes the ability to serve and access live data. Materialize can be deployed anywhere your infrastructure runs.

Use Materialize to do things like deliver fresh context for AI/RAG pipelines, power operational dashboards, and create more dynamic customer experiences without building time-consuming custom data pipelines.

The three most common patterns for adopting Materialize are the following:

Query Offload (CQRS) - Scale complex read queries more efficiently than a read replica, and without the headaches of cache invalidation.
Integration Hub (ODS) - Extract, load, and incrementally transform data from multiple sources. Create live views of your data that can be queried directly or pushed downstream.
Operational Data Mesh (ODM) - Use SQL to create and deliver real-time, strongly consistent data products to streamline coordination across services and domains.

---

## Overview

This repository provides production-ready Terraform modules for deploying Materialize in self-managed environments across AWS, Azure, and Google Cloud Platform. The modules are designed to be composable, allowing you to use them individually or combine them to build complete infrastructure stacks.

### Architecture

A typical Materialize deployment consists of:

**Cloud Infrastructure Layer:**
- **Networking**: VPC/VNet with private and public subnets, NAT gateways, and network security
- **Kubernetes Cluster**: Managed Kubernetes service (EKS, AKS, or GKE) with autoscaling node groups
- **Metadata Store**: Managed PostgreSQL database for Materialize system catalog and metadata
- **Object Storage**: S3/Blob Storage/GCS for Materialize's persistent data layer
- **Load Balancing**: Cloud-native load balancers for exposing Materialize services

**Kubernetes Application Layer:**
- **Materialize Operator**: Kubernetes operator that manages Materialize instances
- **Cert-Manager**: Certificate management for TLS
- **Materialize Instance**: The actual Materialize deployment with configurable resources

### Repository Structure

```
├── aws/                    # AWS-specific infrastructure modules
│   ├── modules/           # Reusable AWS modules (VPC, EKS, RDS, S3, etc.)
│   └── examples/simple/   # Complete AWS deployment example
├── azure/                  # Azure-specific infrastructure modules
│   ├── modules/           # Reusable Azure modules (VNet, AKS, PostgreSQL, Storage, etc.)
│   └── examples/simple/   # Complete Azure deployment example
├── gcp/                    # GCP-specific infrastructure modules
│   ├── modules/           # Reusable GCP modules (VPC, GKE, CloudSQL, GCS, etc.)
│   └── examples/simple/   # Complete GCP deployment example
├── kubernetes/             # Cloud-agnostic Kubernetes modules
│   ├── modules/           # Cert-manager, Materialize instance, etc.
│   └── examples/simple/   # Deployment example for existing (non-cloud-managed) clusters
└── test/                   # Terratest integration tests
```

---

## Cloud Provider Support

### AWS

Complete support for deploying Materialize on Amazon Web Services with EKS, RDS PostgreSQL, and S3.

**Key Features:**
- EKS cluster with **Karpenter** for advanced node autoscaling and efficient resource management
- RDS PostgreSQL for metadata storage
- S3 with IRSA for secure, passwordless access
- Network Load Balancer for service exposure
- Multi-AZ deployment support

**Autoscaling:** Uses [Karpenter](https://karpenter.sh/docs/), to provision right-sized nodes based on pending pod requirements, offering better bin-packing and faster scale-up compared to cluster autoscaler.

**Get Started:** See [aws/examples/simple/README.md](./aws/examples/simple/README.md) for detailed deployment instructions and architecture.

### Azure

Complete support for deploying Materialize on Microsoft Azure with AKS, Azure Database for PostgreSQL, and Azure Storage.

**Key Features:**
- AKS cluster with Cilium networking
- PostgreSQL Flexible Server for metadata storage
- Azure Storage with Workload Identity federation for secure access
- Azure Load Balancer for service exposure
- Multi-zone deployment support

**Autoscaling:** Uses AKS [Node Auto Provisioning](https://learn.microsoft.com/en-us/azure/aks/node-auto-provisioning), Azure's managed [Karpenter](https://github.com/Azure/karpenter-provider-azure), to provision right-sized nodes based on pending pod requirements.

**Get Started:** See [azure/examples/simple/README.md](./azure/examples/simple/README.md) for detailed deployment instructions and architecture.

### GCP

Complete support for deploying Materialize on Google Cloud Platform with GKE, Cloud SQL, and Cloud Storage.

**Key Features:**
- GKE cluster with Workload Identity
- Cloud SQL PostgreSQL for metadata storage
- Cloud Storage with HMAC keys for S3-compatible access
- GCP Load Balancer for service exposure
- Regional deployment support

**Autoscaling:** Uses GKE's native cluster autoscaler that integrates with Google Compute Engine managed instance groups for automated node scaling.

**Get Started:** See [gcp/examples/simple/README.md](./gcp/examples/simple/README.md) for detailed deployment instructions and architecture.

---

## Unsupported Features & Known Limitations

### GCP Storage Authentication

**Limitation:** Materialize currently only supports HMAC key authentication for GCS access (S3-compatible API).

**Current State:** The modules configure both HMAC keys and Workload Identity, but Materialize uses HMAC keys for actual storage access.

**Future:** Native GCS access via Workload Identity Federation or Kubernetes service account impersonation will be supported in a future release, eliminating the need for static credentials.

---

## Getting Started

### Prerequisites

- Terraform >= 1.10
- Cloud provider credentials configured
- kubectl (for managing Kubernetes resources)
- Appropriate cloud provider CLI tools (aws-cli, az, or gcloud)
- Linux or macOS. Some modules clean up cloud resources through `local-exec`
  provisioners, which Terraform runs with `/bin/sh` — unavailable when
  Terraform runs from Windows directly, since it uses `cmd` there. On Windows,
  run Terraform from WSL (Best-Effort only).

### Quick Start

1. **Choose your cloud provider** and navigate to the example directory

    `cd <cloud-provider>/examples/simple`
2. **Review the example README** for cloud-specific prerequisites and configuration
3. **Instantiate modules in your terraform stack**.

    The examples are just that: examples. They aren't meant for you to run directly, but to serve as something to base your own module instantiations on.
4. **Set required variables** in a `terraform.tfvars` file
5. **Deploy the infrastructure:**

```bash
terraform init
terraform plan
terraform apply
```

4. **Connect to your Materialize instance** using the connection details from the Terraform outputs

### Module Usage

All modules can be used independently. For example, if you already have a Kubernetes cluster, you can use just the Materialize-specific modules:

```hcl
module "materialize_instance" {
  source               = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/materialize-instance?ref=<tag>"
  instance_name        = "production"
  instance_namespace   = "materialize"
  metadata_backend_url = "postgres://user:pass@host/db"
  persist_backend_url  = "s3://bucket-name/prefix"
  # ... additional configuration
}
```

Set the `ref=` portion to point at the latest tagged version of this repository.

### Container Image Repositories

By default the modules pull container images from Docker Hub. Docker Hub enforces
pull rate limits, which can throttle or fail image pulls on larger clusters, so
each image repository can be pointed at a mirror or pull-through cache instead.
Image *tags* stay controlled by the existing version variables — set the
repository without a tag or digest.

| Module | Variable | Default |
|---|---|---|
| `kubernetes/modules/materialize-instance` | `environmentd_image_repository` | `materialize/environmentd` |
| `{aws,azure,gcp}/modules/operator` | `orchestratord_image_repository` | Helm chart default (`materialize/orchestratord`) |
| `kubernetes/modules/coredns` | `coredns_image_repository` | `coredns/coredns` |
| `kubernetes/modules/ory-stack` | `selfservice_ui_image_repository` | `materialize/ory-selfservice` |
| `azure/modules/nodepool`, `azure/modules/nap-nodepool`, `gcp/modules/nodepool`, `aws/modules/eks-node-group`, `aws/modules/karpenter-ec2nodeclass` | `disk_setup_image`[^dsi] | `materialize/ephemeral-storage-setup-image:<version>`, `docker.io/`-prefixed on AWS |

[^dsi]: Unlike the others, `disk_setup_image` is a full image reference including the tag.

```hcl
module "materialize_instance" {
  source = "github.com/MaterializeInc/materialize-terraform-self-managed//kubernetes/modules/materialize-instance?ref=<tag>"

  environmentd_image_repository = "myregistry.example.com/materialize/environmentd"
  # ... additional configuration
}
```

Note that the operator derives the `clusterd`, `balancerd`, and `console` image
references from `environmentdImageRef`, reusing everything before the final `/`
as the namespace. Overriding `environmentd_image_repository` therefore redirects
those three images too, as long as the mirror hosts all four as siblings under
one path — the final path segment is the only part that varies, so a flat
`<your-prefix>/<image>` layout works just as well as `<your-prefix>/materialize/<image>`.
A pull-through cache of Docker Hub satisfies this automatically.

Two things to watch when stocking a mirror by hand:

- The `console` image tag is **not** derived from `environmentd_version`. It
  follows the operator image tag, so the console image must be mirrored at the
  operator's version rather than the environmentd version.
- Neither the operator Helm chart nor the Materialize CRD supports image pull
  secrets, so the mirror must be readable either anonymously or with credentials
  available to the nodes (for example an ECR pull through cache reached via the
  node IAM role). The `ory-hydra`, `ory-kratos`, and `ory-polis` modules accept
  `image_pull_secrets`; `ory-selfservice-ui` does not.

The remaining third-party charts (cert-manager, metrics-server, node-local-dns,
and the AWS addons) pull from registries without Docker Hub's rate limits —
`quay.io`, `registry.k8s.io`, and public ECR — and so have no override. The
`ory-kratos`, `ory-hydra`, and `ory-polis` images come from the Materialize OEL
registry proxy and are redirected with the `oel_registry` and `polis_chart_*`
variables. Two Ory images still come from Docker Hub and have no dedicated
variable: Hydra Maester (`oryd/hydra-maester`), set through `hydra_helm_values`
at `hydra-maester.image`, and the Polis TLS sidecar (`nginx/nginx-unprivileged`),
set through `polis_helm_values` at `tlsSidecar.image`.
`{aws,azure,gcp}/modules/monitoring` deliberately names no Helm value paths, so
redirect its images through `additional_values` and its charts through
`chart_registry`.

## Private access over Tailscale

The [`kubernetes/modules/tailscale-operator`](kubernetes/modules/tailscale-operator) module makes a Materialize environment reachable from a [Tailscale](https://tailscale.com) tailnet, so its load balancers can stay internal. It installs the Tailscale Kubernetes operator, which runs the proxies as pods in the cluster. No example uses it by default.

It supports two ways for clients to connect:

- **Service names.** The console is served over HTTPS at one tailnet name, and pgwire as TCP at another. This fits self-managed deployments.
- **Subnet routes.** The proxies advertise private addresses, and clients use those addresses or DNS names that resolve to them. This fits environments that already have DNS names and certificates for private load balancers.

Connectors can also run on VMs outside the cluster. Choose between the two like this:

| | Operator (this module) | Connectors on VMs |
| --- | --- | --- |
| Clouds | Any cluster that allows privileged pods: EKS, AKS, GKE Standard | One module per cloud |
| Where it runs | Pods in the Materialize cluster | VMs in the environment's network |
| What you need access to | The cluster's Kubernetes API, to install a Helm chart | The cloud project and network, to create VMs |
| Console certificate | One Let's Encrypt certificate per name, shared by all replicas | One per VM |
| Replacing a failed proxy | Kubernetes restarts and reschedules the pods | Not based on health today |
| Names | Console and pgwire have different names | Console and pgwire share one name |
| If the cluster is down | Access is down too | The VMs stay up, but have nothing to reach |

Prefer the operator unless you can't install into the cluster, the cluster doesn't allow privileged pods, or you need one name for the console and pgwire. On GKE with Dataplane V2, test pgwire and routes before relying on them. See the [module's README](kubernetes/modules/tailscale-operator/README.md#things-to-know).

## Migrating from the legacy modules

The tooling for migrating from the legacy modules ([terraform-aws-materialize](https://github.com/MaterializeInc/terraform-aws-materialize), [terraform-google-materialize](https://github.com/MaterializeInc/terraform-google-materialize) and [terraform-azurerm-materialize](https://github.com/MaterializeInc/terraform-azurerm-materialize)) has been removed and is no longer supported. You can still find it under `<cloud>/examples/migration` in [earlier releases](https://github.com/MaterializeInc/materialize-terraform-self-managed/tree/v18.0.0) for reference, but we no longer maintain it.

If you're still on the legacy modules, we recommend deploying a new stack with these modules instead of migrating state in place.

## Upgrading

Most of the time, you just need to bump the `ref=<tag>` in all modules. We recommend that you bump all modules to the same version in the same `terraform apply`. We frequently make changes that assume related changes in dependent modules.

Upgrades of the materialize version are included in our tagged releases. We do not recommend overriding the Materialize version, orchestratord version, or helm chart version. Updating the module tags will automatically pick up the latest versions of these components.

We follow semantic versioning with our tags. If a particular version requires additional actions or contains breaking changes, we will list them below.

### Upgrade Notes

#### v19.0.0

##### The Ory stack runs ory-selfservice and enforces stricter sign-in rules

`ory-stack` replaces `oryd/kratos-selfservice-ui-node` with `materialize/ory-selfservice` v0.3.2 and tightens what an IdP can assert. [`kubernetes/modules/ory-selfservice-ui/UPGRADING.md`](kubernetes/modules/ory-selfservice-ui/UPGRADING.md) lists every change. If you already run the Ory stack:

1. **Set the new inputs before applying.**
   - `allowed_email_domains` on every entry in `upstream_identity_providers` and `saml_providers`. Sign-in with any other email domain fails.
   - `require_email_verified = false` on OIDC providers that don't send `email_verified`, such as Microsoft Entra ID.
   - `kratos_cookie_domain` (`ory_kratos_cookie_domain` in the examples). It was derived from the Kratos hostname before. Use the narrowest domain that covers Kratos and the UI.
2. **On AWS, expect two database passwords to rotate.** Each RDS instance now has its own password, so the Hydra and Polis passwords change and the Kratos one is kept. The pods restart with the new DSNs during the apply.
3. **Have everyone sign in again through the IdP after the apply.** Tokens now take `email` and `groups` from the identity's `metadata_public`, which the IdP mapper writes at sign-in. Until a user signs in through the IdP again, consent and token refreshes are refused. Remove the old `groups` trait, which the schema no longer allows, and end every session so the next sign-in goes to the IdP:

   ```bash
   kubectl -n ory port-forward svc/kratos-admin 4434 &
   kubectl -n ory port-forward svc/hydra-admin 4445 &
   # Past 500 identities, repeat with the page_token from the Link header.
   for id in $(curl -s 'localhost:4434/admin/identities?page_size=500' | jq -r '.[].id'); do
     curl -s -X PATCH "localhost:4434/admin/identities/$id" -H 'content-type: application/json' \
       -d '[{"op":"remove","path":"/traits/groups"}]' >/dev/null
     curl -s -X DELETE "localhost:4434/admin/identities/$id/sessions"
     curl -s -X DELETE "localhost:4445/admin/oauth2/auth/sessions/login?subject=$id"
   done
   ```

   The PATCH fails harmlessly for identities without a `groups` trait.

#### v18.1.0

##### Monitoring stack moves to materialize-monitoring v1.7.1

The `monitoring` modules now pin `materialize-monitoring/v1.7.1`, up from v1.6.0.
Nothing needs to change before you apply.
If your `additional_values` sets chart values, check the last item below.

- **The gateway's secret filter can be turned on.**
  The AWS, GCP, and Azure `monitoring` modules take a new `secret_filter` input: `off` (the default), `shadow`, or `on`.
  `on` replaces each credential the filter finds in a log line with `<redacted:RULE_ID>` before the line is stored.
  `shadow` leaves every line as it was and adds a redacted copy of each line `on` would have changed, labeled `secretfilter="shadow"`, so you can see what the filter catches before you turn it on.
  Both scan every log line the gateway handles, which costs gateway CPU.
  The examples show the input commented out.
  See [Secret filtering](https://materializeinc.github.io/materialize-monitoring/operating/production-best-practices/secret-filtering/).
- **A Materialize Ingress dashboard** (`env-ingress`) shows rate, errors, and latency for each hop into an environment: the cloud load balancer, balancerd, the console, and environmentd's SQL and HTTP APIs.
  Its Load Balancer tab draws the load balancer metrics that `provider_metrics` pulls.
  On GCP and Azure, the `simple` examples' pull finds Materialize's load balancer when `enable_provider_metrics` is on.
  On AWS, also uncomment `network_load_balancers` in the `simple` example's `provider_metrics`.
  balancerd's latency and server-side error panels need Materialize v26.50.0, and say so on older versions.
- **New alerts in the default set** fire on nodes that are cordoned or marked for removal: `materialize-node-draining`, `materialize-node-drain-slow`, and `materialize-node-drain-stuck` for nodes running environmentd or clusterd, and `node-drain-stuck` for the rest.
  They link to the [Node drains](https://materializeinc.github.io/materialize-monitoring/operating/runbooks/node-drains/) runbook.
- **Most of the stack's pods restart once** during the apply, including the Alloy gateway and every Loki pod, because most of its images and subcharts move.
- **Metrics sent to a Datadog site outside the US** go to that site's own intake.
  Before, they went to the US intake.
  `datadog_metrics.logs_endpoint` has no effect.
- **If `additional_values` sets chart values**, check them against the new release:
  - `pipeline.logging.gateway.destination.loki`, `pipeline.metrics.gateway.destination.prometheusRemoteWrite`, and both `pipeline.*.gateway.destination.otel` blocks are deprecated.
    They still apply, and the render warns.
    Move each to `pipeline.destinations`; see [Where the gateway writes logs](https://materializeinc.github.io/materialize-monitoring/logs-and-events/storing/#destinations), [Upgrading from `prometheusRemoteWrite`](https://materializeinc.github.io/materialize-monitoring/metrics/storing/#upgrading-from-prometheusremotewrite), and [Move off the deprecated `otel` block](https://materializeinc.github.io/materialize-monitoring/metrics/storing/#otel-migration).
  - The Loki chart refuses `loki.minio`, and any other top-level `loki.*` key it doesn't define.

The full list is in the [v1.7.0 release notes](https://github.com/MaterializeInc/materialize-monitoring/releases/tag/materialize-monitoring/v1.7.0).
[v1.7.1](https://github.com/MaterializeInc/materialize-monitoring/releases/tag/materialize-monitoring/v1.7.1) changes only Alertmanager's config reloader image, which arm64 nodes can't pull in v1.7.0.

#### v18.0.0

Kubernetes version 1.35 on AWS and Azure.

On Azure, the `aks` module and the migration example now also set the default node pool's version. Before, changing `kubernetes_version` upgraded only the control plane, so on an existing cluster this apply also upgrades the default pool's nodes.

Pools created by the `nodepool` module, including the Materialize pools, are not upgraded and stay on their current version. Each `kubernetes_version` bump widens their skew from the control plane, and AKS blocks control plane upgrades once a pool falls too far behind. Upgrade them yourself with `az aks nodepool upgrade --resource-group <rg> --cluster-name <cluster> --name <pool> --kubernetes-version <version>`. This drains and replaces their nodes, so expect Materialize clusters on them to restart.

The GCP simple example now uses the `REGULAR` GKE release channel (the module default) instead of `STABLE`. Applying this to an existing cluster switches its channel in place, and GKE will then upgrade it to the `REGULAR` channel's version.

##### Azure nodes come from Node Auto Provisioning

The Azure modules now use AKS [Node Auto Provisioning](https://learn.microsoft.com/en-us/azure/aks/node-auto-provisioning) (NAP), Azure's managed Karpenter, instead of the cluster autoscaler. The `simple` and `enterprise` examples replace the `materialize_nodepool` module with two NodePools from the new `nap-nodepool` module: `generic`, for generic workloads that don't fit on the default node pool, and `materialize`. The `materialize` nodes use managed OS disks, so swap can use all of their local NVMe disks.

The `aks` module changes in two ways:

- **`enable_node_auto_provisioning` is a new variable, and defaults to `true`.**
- **`default_node_pool_enable_auto_scaling` now defaults to `false`.** AKS refuses NAP while any VMSS node pool autoscales, so the default node pool has a fixed size of `default_node_pool_node_count` (default `1`).

The `nodepool` module is deprecated, and kept only for this migration. You can't apply the new modules in one step: AKS rejects NAP until every VMSS pool stops autoscaling, and the Materialize pods have to move to the new nodes. Plan a maintenance window: enabling NAP updates the AKS cluster in place, with SQL through the load balancer stalling for some seconds.

1. Bump `ref=<tag>` on all modules, but keep your `materialize_nodepool` module.
2. Note how many nodes each pool has:

   ```bash
   kubectl get nodes -L kubernetes.azure.com/agentpool
   ```
3. In the `aks` module, set `enable_node_auto_provisioning = false`, `default_node_pool_enable_auto_scaling = false`, and `default_node_pool_node_count` to the default pool's current node count. Remove `default_node_pool_min_count` and `default_node_pool_max_count`.
4. In the `materialize_nodepool` module, set `autoscaling_config = { enabled = false, node_count = <current node count> }`.
5. `terraform apply` to stop autoscaling on the VMSS pools. The plan updates both node pools in place, and no nodes are added or removed. It also updates the AKS cluster once, to set `node_provisioning_profile.default_node_pools = "None"`. This change has no effect until NAP is on.
6. Remove `enable_node_auto_provisioning = false` from the `aks` module.
7. Copy the `nodepool_generic` and `nodepool_materialize` modules and their `generic_vm_sizes` and `materialize_vm_sizes` locals from the example into your root.
8. Add `module.nodepool_generic` to the `depends_on` of every module that runs on generic nodes, as the examples do: `coredns`, `cert_manager`, `operator` and `monitoring`, and `ory` in `enterprise`. Without it, `terraform destroy` can delete the `generic` NodePool, and its nodes, while those modules are still being uninstalled, and the destroy fails.
9. `terraform init && terraform apply` to enable NAP and create the NodePools. The new NodePools have no nodes yet. NAP adds a `generic` node only when a generic pod doesn't fit on the default node pool.
10. Cordon the old Materialize nodes so the rollout can't schedule new pods onto them. Cordoning doesn't affect pods that are already running:

    ```bash
    kubectl cordon -l 'workload=materialize-instance,!karpenter.sh/nodepool'
    ```

    If your root uses different Materialize node labels, select the old pool with `kubernetes.azure.com/agentpool=<pool name>` instead.
11. Prepare a rollout of your Materialize instances by setting `force_rollout` to a new UUID.
12. `terraform apply` to perform the rollout. NAP provisions `materialize` nodes for the new environmentd and clusterd pods.
13. Verify the new pods are running on nodes labeled `karpenter.sh/nodepool=materialize`, and that the `materialize-disk-setup` pods on those nodes are `Running`:

    ```bash
    kubectl get pods -A -o wide --field-selector spec.nodeName=<node>
    ```
14. Restart balancerd and console, which the rollout doesn't move, and wait for their new pods to be ready. Otherwise SQL connections fail for several seconds when step 17 removes the old nodes:

    ```bash
    kubectl get deployments -n <instance namespace> -o name | grep -E -- '-(balancerd|console)$' |
      xargs kubectl rollout restart -n <instance namespace>
    kubectl get deployments -n <instance namespace> -o name | grep -E -- '-(balancerd|console)$' |
      xargs -n1 kubectl rollout status -n <instance namespace>
    ```
15. Once no environmentd, clusterd, balancerd or console pods are left on the old nodes, remove the `materialize_nodepool` module and any outputs that reference it.
16. In the `depends_on` of `materialize_instance`, replace `module.materialize_nodepool` with `module.nodepool_materialize`, as the examples do.
17. `terraform apply` to delete the VMSS pool and its `disk-setup` resources.

You can lower `default_node_pool_node_count` afterwards. Pods evicted from the removed nodes reschedule onto `generic` NAP nodes. Keep at least two nodes so that AKS's system pods stay available.

If your root declares its own AKS cluster, as `azure/examples/migration` does, it's unaffected. To use NAP there, set `node_provisioning_profile { mode = "Auto", default_node_pools = "None" }` once no node pool autoscales.

##### Kubernetes example allows the operator through its own NetworkPolicy

The operator chart's `egress-to-environmentd` NetworkPolicy selects the operator pods and has only egress rules, so on a CNI that enforces NetworkPolicy it cuts the operator off from the API server and DNS and blocks its conversion webhook and health probes. The operator crash-loops and the Materialize instance never becomes ready. `kubernetes/examples/simple` now adds an `allow-materialize-operator` policy that gives the operator back egress and ingress on 8001 and 3100, and creates the `materialize` namespace itself so the policy exists before the chart is installed.

**Impact on existing roots copied from `kubernetes/examples/simple`:**

- **The `materialize` namespace is now a `kubernetes_namespace` resource**, where the Helm release used to create it. Import it before applying, or the apply fails because the namespace already exists:
  ```sh
  terraform import kubernetes_namespace.materialize_operator materialize
  ```

#### v17.0.0

##### AWS EBS volume tags move from the StorageClass to the CSI driver

The `ebs-csi-driver` module now passes `tags` to the driver's controller as `controller.extraVolumeTags` instead of the `gp3` StorageClass's `tagSpecification_N` parameters. New volumes get the same tags as before. Kubernetes doesn't allow StorageClass parameters to change, so before this change every tag change replaced the StorageClass. Tag changes now update the Helm release in place.

On v9.0.0 or later with non-empty `tags`, this upgrade replaces the `gp3` StorageClass one last time to remove the old parameters. The `simple` and `enterprise` examples make Terraform create the replacement before deleting the old one, and the apply fails with:

```
Error: storageclasses.storage.k8s.io "gp3" already exists
```

**Before applying, delete the StorageClass**, then apply:

```bash
kubectl delete storageclass gp3
```

An apply that has already failed this way recovers the same way. Existing PersistentVolumes and PersistentVolumeClaims aren't affected. New volumes can't be provisioned between the delete and the apply.

Neither the old tags nor the new ones are applied to volumes that already exist. If you're changing tags as part of this upgrade, retag existing volumes yourself, for example with `aws ec2 create-tags`.

##### The monitoring stack can label its data with the Kubernetes cluster's name

The AWS, GCP, and Azure `monitoring` modules take a new `cluster_name` input.
The monitoring stack stamps it as the `cluster` label on every log line, metric sample, and alert, and the `simple` and `enterprise` examples now pass it the EKS, GKE, or AKS cluster's name.
Without it, every install labels its data `cluster="default"`, so two installs that share a Thanos, a Grafana, a Cloud Monitoring project, or a notification channel can't be told apart.

Nothing changes until `cluster_name` is set.
To set it in a root you copied from an example, add the line the examples now have to its `monitoring` module:

```hcl
cluster_name = module.eks.cluster_name # module.gke on GCP, module.aks on Azure
```

The first apply with it set changes `cluster` from `default` to the cluster's name:

- **Metrics start new series** in Thanos and in every other metrics destination, such as Cloud Monitoring or Datadog.
  The old series stop receiving samples, so a query that selects `cluster="default"` stops returning new data.
- **Logs start new streams** in Loki, and `{cluster="default"}` stops matching new lines.
- **Every alert's `cluster` label changes.**
  Alertmanager groups alerts by `cluster`, and PagerDuty and Opsgenie deduplicate on the group, so an alert that's firing when you apply opens a second incident.
  The incident under the old label resolves once Alertmanager stops receiving its alerts.
  Update any silences, inhibition rules, or routes of your own that match `cluster="default"`.

If you already set `clusterName` through `additional_values`, that value still wins; move it to `cluster_name`.

##### GCP modules require google provider 8

The GCP modules now need `hashicorp/google` and `hashicorp/google-beta` `>= 8.0, < 9` (previously `>= 7.22, < 8`). Raise both providers' constraints in your root, then run `terraform init -upgrade`.

The modules don't use anything changed in 8.0. If your root manages other GCP resources, check them against the [google provider 8.0 upgrade guide](https://registry.terraform.io/providers/hashicorp/google/latest/docs/guides/version_8_upgrade). In particular, `google_compute_backend_service` and `google_compute_global_forwarding_rule` now default `load_balancing_scheme` to `EXTERNAL_MANAGED`.

#### v16.0.0

##### Azure modules require azurerm 5

The Azure modules now need `hashicorp/azurerm` 5.4 or later, and the examples pin 5.7.0. Update the `azurerm` version in your root, then run `terraform init -upgrade`.

- **Run `terraform plan` first.** It should show changes but no replacements. If it plans to replace the VNet, a subnet, the AKS cluster, or a Postgres server, stop and open an issue.
- **If the plan updates your AKS cluster, apply in a maintenance window.** The modules ignore the one cluster setting azurerm 5 adds a default for (`node_provisioning_profile.default_node_pools`), so a root built from them shouldn't see a cluster update. An AKS cluster update took up to 16 minutes in testing, and SQL through the load balancer stalled for most of it.
- **If your root declares its own AKS cluster**, as `azure/examples/migration` does, add `node_provisioning_profile { mode = "Manual" }` to it.
- **azurerm 5 no longer registers Azure resource providers for you.** If your subscription hasn't used AKS or Postgres Flexible Server before, add `resource_providers_to_register` to your provider block, as the examples do.

##### Google Cloud metrics export writes Prometheus metrics over OTLP

With `enable_google_cloud_metrics = true`, the GCP `monitoring` module now sends metrics over OTLP to Google's [Telemetry API](https://docs.cloud.google.com/stackdriver/docs/otlp/overview). They land in Cloud Monitoring as `prometheus.googleapis.com/<name>/<kind>` metrics, queryable with PromQL, instead of `workload.googleapis.com/mzmon/<name>`. They are billed per sample ingested rather than per byte, which cost about a thirtieth as much for the same points on a test install.

Nothing changes when `enable_google_cloud_metrics` is false, the default. Before applying with it on:

- **Enable `telemetry.googleapis.com` on the project.** [`scripts/enable-gcp-apis.sh`](scripts/enable-gcp-apis.sh) now includes it. Without it the export is refused and nothing else fails, so the plan gives no warning. `roles/monitoring.metricWriter` is still the only role the export needs.
- **Repoint anything reading `workload.googleapis.com/mzmon/...`**, such as Cloud Monitoring charts or alerting policies, at the new metric types. The old types stop receiving points but are not deleted.
- **Remove `google_cloud_metrics_prefix`.** It is deprecated and ignored, because the Telemetry API has no prefix to choose, and a plan that sets it warns.

The new series carry `collected_by="materialize-monitoring"`, which tells them apart from GKE's own managed collection writing the same metric types. Counters start from zero at the gateway's first scrape, so their raw values differ from Thanos while `rate()` and `increase()` agree.

##### Metrics sent to Datadog or an OTLP backend arrive typed

All three `monitoring` modules move to materialize-monitoring [v0.31.0](https://github.com/MaterializeInc/materialize-monitoring/releases/tag/materialize-monitoring%2Fv0.31.0). Its gateway reads each target's metric types, so `datadog_metrics` and `otlp_metrics` now receive counters as counters and histograms as histograms rather than every series as a gauge. In Datadog a histogram becomes one distribution instead of separate `_bucket`, `_count` and `_sum` gauges, so dashboards and monitors built on the old gauges need updating. Thanos, and the Grafana dashboards reading it, are unchanged.

#### v15.0.0

##### Azure defaults move off retiring VM series

Microsoft is retiring B-series (V1) and no longer grows capacity for Dv3/Dsv3, so four Azure defaults move:

| Where | Was | Now |
|---|---|---|
| `azure/modules/aks`, `default_node_pool_vm_size` | `Standard_D2s_v3` | `Standard_D2s_v5` |
| `azure/examples/simple`, default node pool | `Standard_D4ps_v5` | `Standard_D4ps_v6` |
| Materialize metadata database, both examples | `GP_Standard_D2s_v3` | `GP_Standard_D2ds_v5` |
| Ory database, `azure/examples/enterprise` | `B_Standard_B1ms` | `GP_Standard_D2ds_v5` |

If you use the `aks` module without setting `default_node_pool_vm_size`, upgrading replaces your default node pool with `Standard_D2s_v5` nodes, and the pods on it are rescheduled. To keep your current nodes, set `default_node_pool_vm_size = "Standard_D2s_v3"` in your `aks` module call.

The other three rows change only the example files. Your deployment keeps its current sizes unless you copy the new values into it.

##### Monitoring CRDs install first, so components can ship ServiceMonitors

The examples add a `monitoring_crds` module, which creates the `monitoring` namespace and installs the monitoring CRDs right after the cluster.
They use it to turn on the ServiceMonitors that Karpenter, cert-manager, metrics-server and the other components ship.
A root that does not adopt it is unaffected.

To adopt it in a root based on an example, copy the `monitoring_crds` module, both of its `moved` blocks, and the new arguments on the other modules.
Before applying, check that `terraform plan` shows the namespace and the `mzmon-crds` release as moved, and destroys nothing.
**Without the namespace's `moved` block, Terraform destroys the `monitoring` namespace and the whole monitoring stack with it.**

If the cluster gets these CRDs from elsewhere, such as kube-prometheus-stack, set `install_crds = false`.

##### The enterprise examples' Ory load balancers honor `ingress_cidr_blocks`

With `internal_load_balancer = false`, Hydra, Kratos, the selfservice UI and Polis now admit only `ingress_cidr_blocks` (plus the cluster's own addresses), like the Materialize load balancers already did. If your root sets a narrower `ingress_cidr_blocks` than `0.0.0.0/0`, the next apply locks them down. Before applying:

- **Add every address that reaches Ory:** where your users sign in from, and any server that calls Hydra on its own, such as an MCP connector in claude.ai or ChatGPT. Anthropic's outbound range is `160.79.104.0/21`; use the published egress ranges of any other connector.
- **If Okta pushes SCIM to Polis, generate Okta's ranges first:** `./scripts/update-okta-ip-ranges.sh <cloud>/examples/enterprise <okta-cell>`. Without `okta-scim-source-ranges.json`, Polis no longer admits Okta and provisioning stops. That file and `ory_polis_source_ranges` replace `ingress_cidr_blocks` for Polis, so add your users' addresses to `ory_polis_source_ranges`.

##### The examples use Premium SSD v2 for the metadata database

New deployments of the Azure `simple` and `enterprise` examples get a Premium SSD v2 metadata database. The `database` module's `storage_type` default is still `Premium_LRS`, so a root that calls the module without setting it doesn't change.

**If you apply from the example directory itself, as the install guides do, or copy the updated example into your root, this would replace your metadata server.** The change sets `storage_type = "PremiumV2_LRS"` in the example's `database_config`. Azure can't change a server's storage type in place, so Terraform would delete the server and create an empty one, and Materialize would lose its metadata. The plan shows it as `module.database.azurerm_postgresql_flexible_server.postgres must be replaced`. Before you apply, do one of these:

- **Stay on Premium SSD:** set `storage_type = "Premium_LRS"`, `storage_iops = null` and `storage_throughput = null` in `database_config`.
- **Move to Premium SSD v2:** follow [the migration runbook](scripts/azure-migrate-metadata-premium-ssd-v2.md). A script moves the server with about 2 minutes of downtime, and leaves Terraform tracking the new one.

#### v14.0.0

##### Metadata database defaults to PostgreSQL 18

The Materialize metadata database now defaults to PostgreSQL 18, up from 15. This changes the `postgres_version` default in `aws/modules/database` and the `db_version` default in `gcp/modules/database`, plus the hardcoded version in the AWS and Azure `simple` examples. The Grafana databases and the `migration` examples keep their current versions. The Azure modules now require `azurerm` 4.55.0 or later, which PostgreSQL 18 needs.

**Existing deployments that picked up 15 from a default or a copied example must pin it before bumping `ref=<tag>`:**

- AWS: `postgres_version = "15"` on the `database` module.
- GCP: `db_version = "POSTGRES_15"` on the `database` module.
- Azure: `postgres_version = "15"` in `database_config`.

If you don't pin it, Terraform tries a major version upgrade of the metadata database. What happens next depends on the cloud:

- GCP: the provider upgrades the database in place, and the database is down while the upgrade runs.
- Azure: the provider upgrades the server in place, and the server is down while the upgrade runs.
- AWS: the apply fails partway through, because the module doesn't allow major version upgrades by default. By then, Terraform has already created a new `postgres18` parameter group. Pin 15 and apply again to remove it.

Run `terraform plan` and check that it shows no change to the database version. If you want PostgreSQL 18 on an existing deployment, do the upgrade on purpose in a maintenance window, and take a backup first.

On AWS, the `database` module has two new inputs for this, both defaulting to `false`. Set `allow_major_version_upgrade = true` to allow the upgrade. Set `apply_immediately = true` to run it on this apply rather than in the next maintenance window. The database is down while the upgrade runs.

##### Monitoring stack moves to materialize-monitoring v0.25.1

The `monitoring` modules now pin `materialize-monitoring/v0.25.1`, up from v0.23.0.

**Before applying, delete the Thanos workloads without deleting their pods:**

```bash
kubectl -n monitoring delete statefulset,deployment -l app.kubernetes.io/part-of=thanos,app.kubernetes.io/instance=mzmon --cascade=orphan
```

Thanos's Deployment and StatefulSet selectors change so that they stop matching Loki's pods. Selectors are immutable, so without this step the apply fails at the first Thanos workload. The pods keep running and are re-adopted without a restart. An apply that has already failed this way recovers the same way: run the command, then apply again. Use your own namespace in place of `monitoring` if you set `namespace` on the module. See [Upgrading](https://materializeinc.github.io/materialize-monitoring/operating/upgrading/#thanos-selectors-name-the-chart) in the materialize-monitoring docs.

The same upgrade also changes:

- **Alertmanager** runs two replicas spread across zones. A cluster whose nodes carry no zone label needs `min_zones = 0` on the module.
- **Alertmanager's resources are renamed** and start on new volumes. The old `storage-mzmon-alertmanager-0` PersistentVolumeClaim is left behind and can be deleted. See [Alertmanager: two replicas, renamed](https://materializeinc.github.io/materialize-monitoring/operating/upgrading/#alertmanager-two-replicas-renamed).
- **Dashboards install from a separate `materialize-monitoring-dashboards` release**, which the module creates. Set `enable_dashboards = false` to opt out.
- **Thanos Ruler runs by default** and evaluates every `PrometheusRule` in the cluster.

The full list is in the [v0.24.0](https://github.com/MaterializeInc/materialize-monitoring/releases/tag/materialize-monitoring/v0.24.0) and [v0.25.1](https://github.com/MaterializeInc/materialize-monitoring/releases/tag/materialize-monitoring/v0.25.1) release notes.

##### Storage lifecycle rule changes

The storage modules' default lifecycle rules now match Materialize Cloud's persist buckets: no storage-class tiering, and incomplete multipart uploads are aborted after one day. Persist reads every surviving blob on restart and rehydration, so tiering those blobs to a colder class only adds retrieval fees, higher operation costs, and early-deletion charges when compaction removes them.

**Impact on existing GCP deployments:**

- **The default `SetStorageClass NEARLINE` at 30 days rule is removed from the persist bucket** in `gcp/modules/storage`, replaced by `AbortIncompleteMultipartUpload` at 1 day. Both GCP examples inherit the default, so every deployment that did not set `lifecycle_rules` sees this change on the next apply. Objects already tiered to NEARLINE stay there until rewritten. To keep the old behavior, pass the previous rule explicitly:
  ```hcl
  lifecycle_rules = [{
    action    = { type = "SetStorageClass", storage_class = "NEARLINE" }
    condition = { age = 30 }
  }]
  ```
- **`versioning = true` now plans.** The `version_ttl` rule was built with an API field name the module never mapped to the provider, so any root with versioning on failed at plan time with `Unsupported attribute`. It now emits a `Delete` rule with `days_since_noncurrent_time = var.version_ttl`, and `lifecycle_rules` accepts `condition.days_since_noncurrent_time` too.
- **The `version_ttl` rule is no longer gated on `versioning`**, so it is added even to unversioned buckets, including both examples, where it never matches. Turning versioning off leaves existing noncurrent versions behind, and this rule still expires them. `version_ttl` is now nullable; set it to `null` to drop the rule.

**Impact on existing AWS deployments:**

- **`bucket_lifecycle_rules` in `aws/modules/storage` is now optional**, defaulting to a single rule that aborts incomplete multipart uploads after one day. Roots that pass `[]`, as the examples used to, keep an empty configuration and can drop the argument to pick up the default. Roots that pass their own rules are unaffected.
- **`prefix`, `transition_days`, `transition_storage_class`, and `noncurrent_version_expiration_days` are now optional** in each rule, and a rule may set `abort_incomplete_multipart_upload_days`. A block is only emitted for the fields you set, so an existing rule that sets all of them produces the same configuration as before.
- **Noncurrent versions now expire after 7 days by default.** A new `noncurrent_version_expiration_days` variable (default `7`) adds an `expire-noncurrent-versions` rule to every bucket, whether or not versioning is enabled. If your `bucket_lifecycle_rules` already expire noncurrent versions, set it to `null` to keep only your rule.

**Impact on existing Azure deployments:**

- **Blob versioning is now enabled by default** on the persist storage account (`versioning = true`), along with blob soft delete and a management policy that deletes previous versions, both set by `version_ttl` (default `7` days). Azure ages a previous version from when it was created, not from when it became a previous version, so soft delete is what keeps a deleted blob recoverable for at least `version_ttl` days. Deleted data is kept for up to about `2 * version_ttl` days, which adds to storage cost. Set `versioning = false` and `version_ttl = null` to keep the old behavior. The Azure examples set `versioning = false`, matching the AWS and GCP examples.

##### GCP nodepool disk-setup resources are named per pool

`disk_setup_name` in `gcp/modules/nodepool` now defaults to `"<prefix>-disk-setup"` instead of `"disk-setup"`, so two swap-enabled pools in the same cluster no longer collide on the disk-setup namespace, DaemonSet, and RBAC objects.

**Impact on existing GCP deployments:**

- **Swap-enabled pools that relied on the old default have their disk-setup resources replaced** under the new name on the next apply (in the examples, `disk-setup` becomes `<name_prefix>-mz-disk-setup`). The replacement DaemonSet reruns the swap setup on existing swap nodes. To keep the old name, set `disk_setup_name = "disk-setup"`.

##### GCP internal load balancers get a client firewall rule

GKE L4 firewall reconciliation is disabled, so GKE no longer creates allow rules for internal LoadBalancer Services. Before this release, `gcp/modules/load_balancers` created no client firewall rule for `internal = true`, which left balancerd and the console reachable only from the node subnet. It now creates `<prefix>-lb-internal-ingress-rule`, which allows tcp 8080, 6875, and 6876 from `ingress_cidr_blocks`.

**Impact on existing GCP deployments:**

- **`ingress_cidr_blocks` is now required and must be non-empty, whether the load balancer is internal or external.** Roots that pass `null` or omit it with `internal = true` fail validation. Pass the ranges your clients connect from, such as your VPC, peered VPCs, or on-prem networks.
- **The examples default `ingress_cidr_blocks` to `["0.0.0.0/0"]`**, including `migration`, which used to default to `null`. On an internal load balancer, that admits any source that can route to the VPC. Narrow it if that's too broad.
- Clients in the node subnet that already work stay unaffected.

#### v13.0.0

`aws/modules/monitoring` moves its two telemetry buckets into the S3 account regional namespace, which **replaces both of them**. That namespace is house policy for new buckets: the name is reserved to your account, so no other account can take it and none can ever take it back. This is the whole of the release, and it affects every existing AWS deployment of the monitoring stack. Nothing outside `aws/modules/monitoring` changes, and GCP and Azure are untouched.

**Impact on existing AWS deployments:**

- **Both telemetry buckets are replaced.** The name changes shape, from `<prefix>-mzmon-logs-<random>` to `<prefix>-mzmon-logs-<account>-<region>-an`, and a bucket's name forces a new resource. S3 offers no in-place migration between namespaces — AWS's own guidance is to create the new bucket and copy — so copy anything you need to keep first, or stay on `v12` until you have. Nothing else about the buckets changes: regional endpoints, ARNs, IAM resource patterns, and both backends' configuration are the same as before.
- **How that replacement goes depends on `bucket_force_destroy`, which the module defaults to `false`.** On the default the apply **fails** with `BucketNotEmpty` and both buckets and their contents survive — S3 will not delete a non-empty bucket, and the module would rather stop than discard telemetry nobody said could go. Note that versioning is on by default, so a bucket whose objects have all expired still holds noncurrent versions and delete markers and is not empty. Expect the failure partway through: a replaced bucket's dependents are destroyed ahead of the bucket, so the surviving buckets can be left without their public-access block, encryption, versioning, and lifecycle configuration, and re-running plans the same replacement and fails the same way. To get through it, either set `bucket_force_destroy = true` and accept that **every Loki log and Thanos metric in the buckets is lost**, or empty the buckets yourself once you have copied what you need. The examples already pass `true`, matching their throwaway posture; a root of your own on the default has to choose.
- **The module takes a new required `account_id` variable.** Pass `data.aws_caller_identity.current.account_id` from the root of your configuration, as the examples now do. It is part of the bucket name, and it has to be resolved at the root: the examples put a `depends_on` on this module call, and a module-level `depends_on` defers every data source inside the module to apply time, which would leave the bucket name unknown at plan — and an unknown bucket name is a bucket replacement on every subsequent apply, not just this one.
- **Keep `name_prefix` to 18 characters or fewer.** The account regional suffix takes 31 of the 63 characters S3 allows a bucket name, against the 8 the random suffix took, so the room left for the prefix drops from 40 to 18 — 23 in the shortest region codes, 18 in the longest, so 18 is the number that holds everywhere. A prefix too long for the name is refused at plan time rather than by the S3 API mid-apply. Note that `name_prefix` is shared with the other AWS modules, so shortening it renames a great deal more than the buckets; if that is not something you can do, stay on `v12`.
- **`aws/modules/monitoring` now floors the `hashicorp/aws` provider at `6.37.0`** (`~> 6.37`), the release that added `bucket_namespace`. `terraform init -upgrade` covers it; the other AWS modules keep the `~> 6.0` they picked up in v12.0.0.
- **Deployments in `me-south-1` and `me-central-1` are unaffected.** AWS does not offer account regional namespaces there, so those two regions keep the global namespace and the random suffix, and their buckets are not replaced. If AWS adds support later, adopting it in those regions will be the same breaking change this note describes.

#### v12.0.0

The AWS modules now require the `hashicorp/aws` provider `~> 6.0` (previously `~> 5.0`). The EKS modules moved from `terraform-aws-modules/eks` v20 to v21, which requires provider 6.x and no longer bootstraps the self-managed `aws-node`, `kube-proxy`, and CoreDNS addons on new clusters. Everything the cluster previously inherited from that bootstrap is now managed explicitly: `kube-proxy` as an EKS addon, the `aws-node` service account by the VPC CNI Helm chart, and the CoreDNS service account, RBAC, and `kube-dns` Service by the coredns module.

**Required changes for existing AWS deployments** (in order):

1. **Update your configuration** to match the new example wiring:
   - Pass the new eks-node-group `partition` and `account_id` variables, from `aws_partition` and `aws_caller_identity` data sources at the root of your configuration, as the examples now do. See "Reviewing the plan" below for why this matters.
   - Set `create_coredns_service_account = true`, `create_kube_dns_service = true`, and `kube_dns_service_cluster_ip` on the coredns module, as the examples now do.
   - If your root has other constraints capping `hashicorp/aws` below 6.x, raise them.
2. **Run `terraform init -upgrade`** to install the 6.x provider and the v21 EKS module.
3. **Import the bootstrapped `kube-dns` Service into state** (clusters created with earlier versions of these modules have one; the coredns module now manages it):

   ```sh
   terraform import 'module.coredns.kubernetes_service.kube_dns[0]' kube-system/kube-dns
   ```

   This import path matches our examples. Your path may be different depending on where your coredns module is instantiated.

   Skipping this fails at apply. The API server allocates the ClusterIP before it detects the name collision, so which error you get depends on the existing Service: `failed to allocate IP <addr>: provided IP is already allocated` when it holds the address this module asks for, which is the usual case since both use the 10th address of the service CIDR, and `Service "kube-dns" already exists` when it holds a different one.
4. **Run `terraform plan`, review it against the notes below, then apply.**

**Reviewing the plan:**

- Expected changes: the `kube-proxy` EKS addon (adopts the existing self-managed kube-proxy), the CoreDNS service account and RBAC, a node security-group rule for port 10251, removal of the module's `terraform-aws-modules` tag and of a redundant cluster-encryption IAM policy (the KMS key policy retains the cluster grant), and in-place updates to the coredns and VPC CNI releases.
- **The imported `kube-dns` Service shows an in-place update.** The module narrows the Service selector to the pods it owns, adding `provisioned-by = "materialize"`, and drops any platform-specific labels it does not declare. Narrowing the selector is what moves cluster DNS off the platform CoreDNS and onto `coredns-custom`, which the provisioner then scales to zero. Confirm `coredns-custom` is already serving before you apply, since it becomes the only endpoint behind the cluster DNS address:

  ```sh
  kubectl -n kube-system get pods -l provisioned-by=materialize
  ```

- **No node group or launch template changes are expected.** The eks-node-group module pins the v20 launch-template defaults (AMI release tracking, IMDS hop limit 2, detailed monitoring) precisely so this upgrade does not roll your nodes. If your plan shows node groups or launch templates being replaced, stop and investigate before applying.
- **No `aws_iam_role_policy_attachment` replacements are expected.** If the plan shows them with `policy_arn = (known after apply)`, do not apply it — that replacement silently detaches the managed policies from the live node role (the create is an AWS no-op, the deposed destroy detaches). It means the `partition`/`account_id` variables from step 1 are not reaching the node group module: the examples put a `depends_on = [module.vpc_cni]` on the node group call (so new clusters have a CNI before nodes boot), and a module-level `depends_on` defers every data source inside the module to apply time whenever the depended-on module has pending changes — without the two variables, the upstream module's own partition lookup is deferred and the policy ARNs derived from it become unknown. If you have already applied such a plan, run plan and apply again to re-attach the policies.

**Behavior notes (no action needed):**

- The coredns deployment rolls onto a new `coredns-custom` service account. This is a rolling update and the `kube-dns` Service selects old and new pods alike, so DNS stays up throughout.
- The networking module moves from `terraform-aws-modules/vpc` v5 to v6. That major exists only to require provider 6.x — no inputs were renamed and no outputs removed — so no VPC, subnet, or endpoint changes are expected in the plan.
- This crosses the aws provider 5.x → 6.x major version boundary. The modules in this repository do not use any of the fields removed in 6.0, but if you manage additional AWS resources in the same configuration, review the [aws provider 6.0 upgrade guide](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/guides/version-6-upgrade) for changes affecting them.

**Impact on existing GCP deployments:**

- The coredns module's managed service account, cluster role, and binding are renamed from `coredns`/`system:coredns` to `coredns-custom`, so they can never collide with platform-owned objects. The next apply destroys and recreates them under the new names and moves the coredns deployment onto the new service account.
- **On GKE that move requires replacing the deployment, not updating it.** GKE Warden refuses to let a workload in `kube-system` change its service account (`no-update-kube-system-service-account`), so a plain apply fails with `admission webhook "warden-validating.common-webhooks.networking.gke.io" denied the request`. Terraform destroys the old `coredns` service account before it reaches the deployment, so a failed apply leaves the running pods pointed at a service account that no longer exists: they keep serving DNS on their already-mounted tokens, but the ReplicaSet can no longer create replacements, and this module has already scaled `kube-dns` to zero. Bring the platform DNS back up as a fallback, replace the deployment, then stand the fallback down again:

  ```sh
  kubectl -n kube-system scale deployment kube-dns --replicas=2
  kubectl -n kube-system rollout status deployment kube-dns

  terraform apply -replace='module.coredns.kubernetes_deployment.coredns'

  kubectl -n kube-system scale deployment kube-dns --replicas=0
  ```

  The fallback works because GKE's `kube-dns` Service selects on `k8s-app=kube-dns`, which both the platform pods and this module's pods carry. The last step is manual: the scale-down provisioner only runs when its triggers change, and they do not change on this apply.

**Impact on the monitoring stack (all clouds):**

The monitoring stack gains in-cluster TLS, on by default. Only `modules/monitoring` and the observability components it installs are affected.

- **cert-manager is now required wherever `enable_observability` is on.** The examples install it; a root of your own must do the same or set `certificates_enabled = false`. With certificates on and the CRDs absent, the apply fails on an unknown `cert-manager.io/v1` kind. A root that calls the module directly also needs `module.cert_manager` in its `depends_on`, or the Helm release races the CRDs.
- **`internal_tls` defaults to `authenticate`, so the stack's own components require client certificates from each other.** Upgrading a running stack, apply `internal_tls = "present"` first and let it settle: Kubernetes does not order a server's rollout against its clients', and a one-step cutover drops telemetry on any hop whose server pod rolls first. A new deployment can go straight to the default.
- **Anything outside the chart that writes to the Alloy gateway must present a client certificate** — an application remote-writing metrics to `9090`, or sending OTLP to `4317`/`4318`, is refused at the TLS handshake. Park at `internal_tls = "present"` while you roll certificates out to those senders, or `"encrypt"` if they cannot present one at all.
- Bring your own PKI with `internal_issuer_ref`; left unset, the chart bootstraps a root scoped to the monitoring release. See each cloud's `modules/monitoring/README.md` for the new inputs, and [Securing the stack](https://materializeinc.github.io/materialize-monitoring/operating/securing/) for what each phase does and does not buy.

#### v11.0.0

Grafana gains durable state and a way to reach it. Both are opt-out rather than opt-in: the previous release left Grafana on SQLite in an `emptyDir` and reachable only through `kubectl port-forward`, which is fine for a bundled extra and not for the primary interface to the stack.

**Impact on existing deployments:**

- **`enable_observability` now defaults to `true` in the `simple` examples**, matching `enterprise`. The monitoring stack is opt-out rather than opt-in: bumping `ref=<tag>` on a `simple` root that never set the variable installs the whole stack — Loki, Thanos, Grafana, Alertmanager, kube-state-metrics, Alloy — along with its object storage and cloud identities. Set `enable_observability = false` to keep it off. The `generic` node pool may need to grow to fit it; see the v10.0.0 note below for what the stack runs.
- Two new billable resources per deployment, **created whenever `enable_observability` is on**: the smallest PostgreSQL instance the cloud offers (`db.t4g.micro`, `db-f1-micro`, `B_Standard_B1ms`) and an internal L4 load balancer. With observability now defaulting on everywhere, bumping `ref=<tag>` creates both on `simple` and `enterprise` alike unless you turn it off.
- The database holds Grafana's own state — users, service accounts and API tokens, annotations, dashboard versions, preferences. Set `grafana_database = null` on the monitoring module block to skip it and keep the previous SQLite behaviour, or point at a database you already run with `grafana_database_host` and friends. **Switching to it does not carry existing state over**; Grafana has no SQLite-to-PostgreSQL migration, so export anything you care about through its HTTP API first.
- The load balancer is internal by default, and allowlisted to `ingress_cidr_blocks`. Going public needs `internal_load_balancer = false`, and a public load balancer whose allowlist is still `0.0.0.0/0` is **refused at plan time** for Grafana specifically.
- Nothing terminates TLS, and Grafana has no identity provider until you configure one, so the generated admin password is the whole of the access control. Treat it as internal-only until both are addressed. Do not set `security.cookie_secure` in the meantime: it marks the session cookie `Secure`, the browser then stops sending it over the plain-HTTP connection that works, and login breaks entirely.
- `grafana_url` keeps its name; its meaning becomes conditional. It is the hostname you supplied, else the load balancer's address, else the in-cluster Service. Nothing here publishes DNS for a hostname you supply.
- **AWS only:** `aws/modules/monitoring` now requires the `alekc/kubectl` provider, for the `TargetGroupBinding` that attaches its NLB to the Grafana Service. The examples already configure it; a root that calls the module directly must add it, and also now supplies `vpc_id`, `subnet_ids`, and `node_security_group_id` inside `grafana_load_balancer`.
- **AWS only: the Grafana NLB is replaced, and its DNS name changes.** The load balancer's name is now generated from a short prefix rather than derived from `name_prefix`, because a derived name is capped at 32 characters and collides between two deployments whose prefixes agree in their first 18 (`materialize-staging-blue` and `-green` both produced `materialize-stagin-mzmon-grafana`). Anyone already reaching Grafana through the v11.0.x NLB gets a **new address** on this bump: repoint any DNS record or `grafana_host` that names the old one. Set `grafana_nlb_name` to pin a specific name instead — at the cost of `create_before_destroy`, so replacements become a short outage.
- New outputs: `grafana_load_balancer_address`, `grafana_database_endpoint`, and `grafana_database_password` on all three clouds, plus `grafana_load_balancer_arn` and `grafana_load_balancer_security_group_id` on AWS.

See each cloud's `modules/monitoring/README.md` for the full input and output list, and [Reaching Grafana](https://materializeinc.github.io/materialize-monitoring/getting-started/terraform/#reaching-grafana) for why the load balancers are L4 and what moving to L7 would take.

#### v10.0.0

We have introduced a new observability stack that replaces the previous Prometheus + Grafana stack. The new stack is cloud-native and supports logs, metrics, and dashboards.

`kubernetes/modules/prometheus` and `kubernetes/modules/grafana` are replaced by `aws/modules/monitoring`, `gcp/modules/monitoring`, and `azure/modules/monitoring`, which install the [`materialize-monitoring`](https://github.com/MaterializeInc/materialize-monitoring) charts. The two legacy modules are **removed**, not deprecated in place. If you referenced `kubernetes/modules/prometheus` or `kubernetes/modules/grafana` directly rather than through an example, that reference breaks on this version — pin the previous major until you have migrated to the monitoring module for your cloud.

The old stack vendored a point-in-time dashboard copy and a legacy scrape config, collected metrics only, and ran a single Prometheus on a `ReadWriteOnce` volume with 15 days of retention. The new one adds logs (Loki), object-storage-backed metrics (Thanos), alerting, and the Alloy collection pipeline, and gets its dashboards and scrapers from released chart artifacts rather than copies.

**Impact on existing deployments:**

- The `prometheus` and `grafana` Helm releases and their PersistentVolumeClaims are **destroyed**. Up to 15 days of local Prometheus data goes with them — there is no backfill, and the new stack begins collecting at install. Anything hand-created in the old Grafana (dashboards, users, saved queries) does not carry over.
- The `prometheus_url` output is gone, replaced by `metrics_url` (Thanos Query) and `logs_url` (Loki). Thanos Query is Prometheus-API-compatible, so consumers of the old URL work against the new one — only the host and port change.
- `grafana_url` and `grafana_admin_password` keep their names and meaning. Grafana remains `ClusterIP`, so reaching it is still `kubectl -n monitoring port-forward svc/grafana 3000:80`.
- New cloud resources are created: storage for each backend (logs and metrics) plus a per-backend cloud identity bound to the in-cluster ServiceAccount.
  - **AWS** — an S3 bucket and an IRSA role per backend.
  - **GCP** — a GCS bucket and a Google service account per backend, bound with `roles/iam.workloadIdentityUser`. Requires Workload Identity on the cluster, which the `gke` module already sets.
  - **Azure** — one storage account with a blob container per backend, a user-assigned managed identity per backend holding `Storage Blob Data Contributor` scoped to its own container, and a federated identity credential per ServiceAccount. Requires both `oidc_issuer_enabled` and `workload_identity_enabled` on the cluster, which the `aks` module already sets. The account is created with `shared_access_key_enabled = false`, so nothing falls back to a shared key.
- Node pool capacity: the new stack runs microservice Loki, Thanos, Grafana, Alertmanager, kube-state-metrics, and two Alloy roles, against the previous stack's single Prometheus and Grafana. The `generic` pool may need to grow, or the first apply lands unschedulable pods.
- If you set `install_metrics_server = false` on the operator module, set `install_metrics_server = true` on the monitoring module in the same change — the Materialize Console depends on the metrics API for cluster metrics.
- **Azure only:** the Entra Workload ID webhook only mutates pods labelled `azure.workload.identity/use: "true"`, and the monitoring module applies that label for you. It reaches Thanos through `global.commonLabels` rather than a `podLabels` the Thanos chart does not have, so the label also appears on Thanos object metadata. That is cosmetic — it is not in any workload selector, so it is safe on an existing install.

`enable_observability` keeps its name and its defaults (`false` in `simple`, `true` in `enterprise`).

#### v9.0.0

The `materialize-instance` module now enables role-based access control by default. A new `enable_rbac` variable (bool, default `true`) sets `spec.enableRbac` on the Materialize CR. Previously the module never set the field, so it fell back to the CRD default (`false`) and the operator launched environmentd with `enable_rbac_checks=false`, meaning privilege checks were not enforced.

**Impact on existing deployments:**

- Bumping `ref=<tag>` turns on privilege checks for existing instances. Any role that was relying on unenforced privileges loses access until it is granted the privileges it needs. `mz_system` remains a superuser, so bootstrap and admin automation running as `mz_system` is unaffected.
- Review the grants for your application roles before applying. See [Access control](https://materialize.com/docs/security/self-managed/access-control/) and [`GRANT PRIVILEGE`](https://materialize.com/docs/sql/grant-privilege/) for the privileges each object type requires.
- To keep the previous behavior, set `enable_rbac = false` on the `materialize-instance` module.

The GCP examples now default `region` to `us-east1` (previously `us-central1`), for capacity availability. This affects the `region` variable defaults in `gcp/examples/simple` and `gcp/examples/enterprise`. `gcp/examples/migration` deliberately keeps `us-central1`, because its `region` describes an existing deployment being adopted into new state rather than where new deployments should go. The reusable `gcp/modules/*` take `region` as a required input and are unchanged.

**Impact on existing deployments:**

- **If you deployed the simple or enterprise GCP example without setting `region`, you must now set it explicitly to `us-central1` before upgrading.** Otherwise the new default applies and `terraform plan` will show a destructive, data-losing teardown and recreation of every regional resource in `us-east1`:

  ```hcl
  region = "us-central1"
  ```

  After setting it, confirm `terraform plan` reports no changes to regional resources.
- Regional resources that are replaced: the GKE cluster and its node pools (the node pools are a separate `nodepool` module, so they are replaced independently of the cluster), the Cloud SQL instance, the GCS bucket, the subnet, and the Cloud Router and Cloud NAT.
- The VPC network itself is **not** replaced — `google_compute_network` is global, as are the `load_balancers` module's firewall rules, the private-services `google_compute_global_address`, and the service networking peering connection. Only the regional resources above churn.
- The load balancers are not region-parameterized in Terraform (the `load_balancers` module has no `region` input; it creates `kubernetes_service` objects of type `LoadBalancer`). They still get new IP addresses, because GKE provisions fresh regional forwarding rules for the Services in the replacement cluster. Repoint any DNS records afterwards — the enterprise example in particular needs its console, balancerd, Hydra, Kratos, and selfservice UI A records updated, and cert-manager cannot issue browser-facing certs until those resolve.
- Pay particular attention to Cloud NAT: recreating it in a new region changes your egress IP addresses, which breaks any downstream allowlists that pin them, and makes any static regional `nat_ips` addresses unusable in the new region.
- If you already pass `region` explicitly (including all consumers of `gcp/modules/*`), there is no impact.
- To actually move an existing deployment to `us-east1`, treat it as a new deployment plus a data migration. GCP cannot relocate these resources in place, so there is no in-place `terraform apply` path between regions.
- `gcp/README.md`'s `node_locations` examples now use `us-east1-b` and `us-east1-d`. `node_locations` must name zones inside the cluster's region. The module only regex-checks the `region-zone` string shape, so copies of the old `us-central1-*` examples pass `terraform validate` and `plan` and then fail at apply from the GKE API. Note `us-east1` has no `-a` zone.

##### Minimum Terraform Version

The default floor of terraform is now 1.10 which was released before 2025-01-01.
This fixes some buggy behavior with source references that contain a `/` in the tag name.
The recommended version remains any stable version of terraform: 1.14 and 1.15 at this time.

#### v8.0.0

The GCP modules now require the `hashicorp/google` provider `>= 7.22, < 8` (previously `>= 6.31, < 6.51.0`). This is required by the upgrade of the upstream `terraform-google-modules/sql-db/google` module to v28, which no longer supports google provider 6.x.

**Impact on existing deployments:**

- `terraform init -upgrade` is required to install the 7.x provider and update your lockfile. If your root module has other provider constraints capping `hashicorp/google` below 7.x, init will fail until those are raised as well.
- This crosses the google provider 6.x → 7.x major version boundary. The modules in this repository do not use any of the fields removed in 7.0, but if you manage additional GCP resources in the same configuration, review the [google provider 7.0 upgrade guide](https://registry.terraform.io/providers/hashicorp/google/latest/docs/guides/version_7_upgrade) for changes affecting them.
- Run `terraform plan` against your existing state before applying and review any unexpected diffs introduced by the provider upgrade.

#### v7.0.0

The GCP `networking` module now requires a list of strings rather than a single string for `var.routes.tags`.

#### v6.0.0

The AWS `karpenter-nodepool` module no longer hardcodes `terminationGracePeriod: 300s` on Karpenter NodePools. A new `termination_grace_period` variable controls it and defaults to `null` (unset).

With a `terminationGracePeriod` set, Karpenter replaces drifted nodes (for example, after changing the node pool's instance types) even when pods carry the `karpenter.sh/do-not-disrupt` annotation — the annotation and PDBs only delay eviction until the node's termination deadline. Materialize instance pods were therefore force-evicted about 5 minutes after any node pool change. With it unset, do-not-disrupt pods block disruption until a Materialize rollout moves them.

The AWS examples now set `termination_grace_period = "300s"` on the generic pool (matching the previously hardcoded value; its workloads tolerate eviction) and leave it unset on the materialize pool.

**Impact on existing deployments:**

Karpenter stamps `terminationGracePeriod` into each NodeClaim when the node is created and never updates it afterwards; changing the NodePool only marks existing nodes as Drifted. Existing materialize nodes were created with `300s` baked in, so the first `terraform apply` that changes the NodePool template (including removing `terminationGracePeriod`) drift-replaces them, and their baked-in deadline bypasses do-not-disrupt one final time. Materialize pods restart with a short interruption.

If a one-time restart of your Materialize instances is acceptable, bump `ref=<tag>` and apply. The replacement nodes are created without `terminationGracePeriod`, and node pool changes from then on respect do-not-disrupt.

To migrate without downtime, keep the old pool's template unchanged and move pods to a new pool first, similar to the GCP node pool migration in v5.0.0:

1. Bump `ref=<tag>` on all modules, and set `termination_grace_period = "300s"` on your existing materialize nodepool module instance. This matches the value the module previously hardcoded, so the NodePool template is unchanged and no nodes drift. Keep the generic pool at `"300s"` (as the examples do) and its nodes don't drift either.
2. `terraform apply`. There should be no changes to the `termination_grace_period` on the node pools.
3. Add a second materialize nodepool module instance with a new `name` (for example `materialize2`), the same `nodeclass_name`, labels, and taints, but `termination_grace_period` should be unset.
4. `terraform init && terraform apply` to create the new NodePool. It has no nodes yet.
5. Prevent the old NodePool from provisioning new nodes by setting `limits = { cpu = "0" }` on the old materialize nodepool module instance. Limits are not part of the NodePool template, so this does not drift the existing nodes.
6. `terraform apply` to cap the old NodePool. Do this before cordoning: if the pool were still uncapped when its nodes are cordoned, any pending pods could cause Karpenter to provision fresh (uncordoned) nodes from the old pool.
7. Cordon the old pool's nodes so the rollout's new pods cannot be scheduled onto them. Cordoning only blocks new scheduling; the pods already running there are unaffected:

   ```bash
   kubectl cordon -l karpenter.sh/nodepool=materialize
   ```
8. Prepare a rollout of your Materialize instances by setting the `force_rollout` field to a new UUID. If you have reverted to the `v1alpha1` version of the Materialize CRD, also set `request_rollout` to the same UUID.
9. `terraform apply` to perform the rollout. The old pool's nodes are cordoned and the pool is capped, so Karpenter provisions capacity from the new pool for the new-generation pods.
10. Verify the new environmentd and clusterd pods are running on the new pool's nodes. Once the old nodes are empty, Karpenter consolidates them away (`WhenEmpty`, after 60s); cordoning does not block this.
11. Remove the old nodepool module instance (with its `termination_grace_period = "300s"` pin and `limits` cap) from your configuration.
12. `terraform apply` to delete the old NodePool.

#### v5.0.0

The GCP examples default to new machine types for higher performance and due to capacity constraints with the previous types:

- Generic node pool: `e2-standard-8` → `c4-standard-8`
- Materialize node pool: `n2-highmem-8` → `c4a-highmem-8-lssd` (Arm-based; local SSDs are bundled, so `local_ssd_count` is now 2)
- Cloud SQL: `db-custom-2-4096` → `db-custom-N4-2-4096` with `HYPERDISK_BALANCED` disk (N4 does not support `PD_SSD`)

The nodepool module gained a `disk_type` variable. C4 and C4A only support Hyperdisk boot disks, and an existing node pool keeps its old disk type when the machine type changes, so set `disk_type = "hyperdisk-balanced"` (the examples now do) when moving to these machine types.

**Impact on existing deployments:**

These changes are for the examples. You are not required to change your existing infrastructure at this time, but future testing and performance profiling will be done using the newer machine and disk types. As such, we recommend updating your configuration at your convenience.

- **Node pools**: Do not change the machine type on an existing materialize node pool. Instead, migrate blue-green:
  1. Bump `ref=<tag>` on all modules, keeping your existing machine types, `disk_type`, and database tier unchanged. The tag bump alone doesn't modify existing node pools (`disk_type` defaults to `null`), and it makes the new `disk_type` variable available for the next step. Don't set `disk_type` on the old pool — Hyperdisk is not supported on the older machine series.
  2. Add a new nodepool module instance with the new machine type and `disk_type` (use a new `prefix` so the pool gets a distinct name), keeping the old pool unchanged. For a swap-enabled pool, also set a distinct `disk_setup_name` (e.g. `disk-setup-v2`) — it names the disk-setup namespace and daemonset, which otherwise collide with the old pool's. Also update the `local_ssd_count` for the new instance type (`c4a-highmem-8-lssd` has 2, for example).
  3. `terraform apply` to create the new node pool.
  4. Add a decommission taint to the old pool's `node_taints`, for example:

     ```hcl
     node_taints = [
       # ... existing taints ...
       {
         key    = "materialize.cloud/decommissioned"
         value  = "true"
         effect = "NO_SCHEDULE"
       }
     ]
     ```

     Taints update in place (no pool replacement) on the provider versions these modules require. Running pods are not evicted, but no new pods schedule to the old pool, and the cluster autoscaler will not scale it up for pending pods, since they don't tolerate the taint. Use a taint key the Materialize pods don't tolerate (not `materialize.cloud/workload` or `kubernetes.io/arch`).
  5. `terraform apply` to apply the decommision taint to the old pool.
  6. Prepare a rollout of your Materialize instances by setting the `force_rollout` field to a new UUID. If you have reverted back into the `v1alpha1` version of the Materialize CRD, also set `request_rollout` to the same UUID.
  7. `terraform apply` to perform the rollout.
  8. Verify the new environmentd and clusterd pods are only scheduled onto the new pool.
  9. Remove the old nodepool module instance from your configuration.
  10. `terraform apply` to delete the old pool.
- **Cloud SQL**: Do **not** adopt the new tier and disk type on an existing instance. `disk_type` changes force instance replacement, which destroys the Materialize metadata database, and Cloud SQL reserves deleted instance names for up to a week, so the recreate also fails with a 409. Keep existing instances pinned to their current tier (`db-custom-2-4096`) and disk type (`PD_SSD`); the N4 default is for new deployments only.

C4, C4A, and N4 are not available in every region. Verify availability in your region before upgrading, or keep the previous types.

#### v4.0.0

Default to v1 of the Materialize CRD.

Changes will be rolled out immediately, without needing to update the `request_rollout` variable.

#### v3.0.0

Kubernetes version 1.34.

#### v2.0.0

Kubernetes version 1.33.

---

## Development & Contributing

We welcome contributions! Please see [CONTRIBUTING.md](./CONTRIBUTING.md) for development setup, testing instructions, and contribution guidelines.

### Documentation Generation

This project uses [terraform-docs](https://terraform-docs.io/) to auto-generate module documentation. To regenerate documentation after making changes:

```bash
.github/scripts/generate-docs.sh
```

### Testing

The repository includes comprehensive integration tests using Terratest. See [test/README.md](./test/README.md) for testing architecture and instructions.

---

## License

See [LICENSE](./LICENSE) file for details.

---

## Support

- **Documentation**: [materialize.com/docs/self-managed](https://materialize.com/docs/self-managed/)
- **Community**: [Materialize Community Slack](https://materialize.com/s/chat)
- **Issues**: [GitHub Issues](https://github.com/MaterializeInc/materialize-terraform-self-managed/issues)
