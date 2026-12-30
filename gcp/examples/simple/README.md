# Example: Simple Materialize Deployment on GCP

This example demonstrates how to deploy a complete Materialize environment on Google Cloud Platform using the modular Terraform setup from this repository.

---

## What Gets Created

This example provisions the following infrastructure:

### Networking
- **VPC Network**: Custom VPC with auto-create subnets disabled
- **Subnet**: 192.168.0.0/20 primary range with private Google access enabled
- **Secondary Ranges**: 
  - Pods: 192.168.64.0/18
  - Services: 192.168.128.0/20
- **Cloud Router**: For NAT and routing configuration
- **Cloud NAT**: For outbound internet access from private nodes
- **VPC Peering**: Service networking connection for Cloud SQL private access

### Compute
- **GKE Cluster**: Regional cluster with Workload Identity enabled
- **Generic Node Pool**: c4-standard-8 machines, autoscaling 2-5 nodes, 50GB disk, for general workloads
- **Materialize Node Pool**: c4a-highmem-8-lssd machines (Arm-based), autoscaling 2-5 nodes, 100GB disk, 2 bundled local SSDs, swap enabled, dedicated taints for Materialize workloads
- **Service Account**: GKE service account with workload identity binding

### Database
- **Cloud SQL PostgreSQL**: Private IP only (no public IP)
- **Tier**: db-custom-N4-2-4096 (N4 series, 2 vCPUs, 4GB memory)
- **Database**: `materialize` database with UTF8 charset
- **User**: `materialize` user with auto-generated password
- **Network**: Connected via VPC peering for private access

### Storage
- **Cloud Storage Bucket**: Regional bucket for Materialize persistence
- **Access**: HMAC keys for S3-compatible access (Workload Identity service account with storage permissions is configured but not currently used by Materialize for GCS access, in future we will remove HMAC keys and support access to GCS either via Workload Identity Federation or via Kubernetes ServiceAccounts that impersonate IAM service accounts)
- **Versioning**: Disabled (for testing; enable in production)

### Kubernetes Add-ons
- **cert-manager**: Certificate management controller for Kubernetes that automates TLS certificate provisioning and renewal
- **Self-signed ClusterIssuer**: Provides self-signed TLS certificates for Materialize instance internal communication (balancerd, console). Used by the Materialize instance for secure inter-component communication.

### Materialize
- **Operator**: Materialize Kubernetes operator in `materialize` namespace
- **Instance**: Single Materialize instance in `materialize-environment` namespace
- **Load Balancers**: GCP Load Balancers for Materialize access

---

## Required APIs

Your GCP project needs the following APIs enabled:

```bash
gcloud services enable cloudresourcemanager.googleapis.com    # Project metadata and IAM bindings
gcloud services enable compute.googleapis.com                 # VPC, subnets, Cloud NAT, firewalls, GKE nodes
gcloud services enable container.googleapis.com               # GKE cluster and node pools
gcloud services enable iam.googleapis.com                     # Service accounts and Workload Identity
gcloud services enable iamcredentials.googleapis.com          # Short-lived credentials for Workload Identity
gcloud services enable iap.googleapis.com                     # IAP TCP forwarding, only for gcp/modules/iap_tunnel
gcloud services enable pubsub.googleapis.com                  # GKE upgrade notifications (enabled by default)
gcloud services enable servicenetworking.googleapis.com       # Private services access for Cloud SQL
gcloud services enable secretmanager.googleapis.com           # Tunnel token for gcp/modules/cloudflared-connector
gcloud services enable serviceusage.googleapis.com            # Required in order to enable any of the above
gcloud services enable sqladmin.googleapis.com                # Cloud SQL for PostgreSQL
gcloud services enable storage.googleapis.com                 # Cloud Storage buckets and HMAC keys
gcloud services enable telemetry.googleapis.com               # Monitoring's metrics export (enable_google_cloud_metrics)
```

Or enable all of them in one command with
[`scripts/enable-gcp-apis.sh`](../../../scripts/enable-gcp-apis.sh), which is
safe to re-run:

```bash
../../../scripts/enable-gcp-apis.sh YOUR_PROJECT_ID
```

Enabling an API takes a minute or two to propagate. If a `terraform apply`
immediately afterwards reports a service as disabled, wait and re-run it.

## Required Permissions

Enabling the APIs is not sufficient on its own. The identity running `terraform apply` also needs roles to create the resources — most commonly missed are `roles/storage.hmacKeyAdmin`, `roles/iam.serviceAccountUser`, and `roles/pubsub.admin`.

See [Required Permissions](../../README.md#required-permissions) in the GCP modules README for the full list, a script to grant it, and how to deploy without project-level IAM permissions.

## Getting Started

### Step 1: Set Required Variables

Before running Terraform, create a `terraform.tfvars` file with the following variables:

```hcl
project_id  = "my-gcp-project"
name_prefix = "simple-demo"
region      = "us-east1"
license_key = "your-materialize-license-key"  # Optional: Get from https://materialize.com/self-managed/
labels = {
  environment = "demo"
  created_by  = "terraform"
}
```

**Required Variables:**
- `project_id`: GCP project ID
- `name_prefix`: Prefix for all resource names
- `region`: GCP region for deployment
- `labels`: Map of labels to apply to resources
- `license_key`: Materialize license key (required for production use)

**Optional Variables:**
- `k8s_apiserver_authorized_networks`: List of authorized CIDR blocks for GKE API server access (defaults to `[{ cidr_block = "0.0.0.0/0", display_name = "Default Placeholder for authorized networks" }]`)
- `ingress_cidr_blocks`: List of CIDR blocks allowed to reach the Load Balancer (defaults to `["0.0.0.0/0"]`)
- `ingress_cidr_blocks_by_service`: Per-service allowlists that replace `ingress_cidr_blocks` for one group of load balancers (defaults to `{}`, so every group uses `ingress_cidr_blocks`). `console` covers the console, `balancerd` covers pgwire (6875) and the HTTP API (6876), and `grafana` covers Grafana. For example, `{ console = ["203.0.113.0/24"], balancerd = ["198.51.100.10/32"] }` lets an office reach the console while only one host reaches pgwire.
- `internal_load_balancer`: Whether to use an internal load balancer (defaults to `true`)

### Configuring GKE API server access to specific IP ranges

To restrict GKE API server access to specific IP ranges:

1. Get your public IP and convert to CIDR:
```bash
MY_IP=$(curl -s https://ipinfo.io/ip)
MY_IP_CIDR="${MY_IP}/32"  # Single IP, or use: whois $MY_IP | grep route
echo $MY_IP_CIDR
```

2. Add to `terraform.tfvars`:
```hcl
k8s_apiserver_authorized_networks = [
  {
    cidr_block   = "X.X.X.X/32"  # Replace with your IP from step 1
    display_name = "My office network"
  },
  {
    cidr_block   = "203.0.113.0/24"
    display_name = "VPN endpoint"
  }
]
```

**Note**: Public IP addresses may change since they are allocated by your ISP. These steps should be used in environments where the CIDR is static (e.g., corporate networks with fixed IP ranges, VPN endpoints, or static IP services). For dynamic IP environments, consider using broader CIDR ranges or alternative access methods.

### Configuring Load Balancer Ingress CIDR Blocks

To restrict Load Balancer access to specific IP ranges:

```hcl
ingress_cidr_blocks = ["203.0.113.0/24", "198.51.100.0/24"]
```

### Hostnames and Let's Encrypt from a Cloud DNS zone

With a Cloud DNS managed zone, the example can put the console and balancerd on hostnames in
it and get publicly trusted certificates for them from Let's Encrypt:

```hcl
dns = {
  zone_name   = "example-com"    # the managed zone's name, not its DNS name
  stem_domain = "mz.example.com" # defaults to the zone's domain
  letsencrypt = {
    acme_email = "platform-team@example.com"
  }
}
```

The console answers on `mz.example.com` and balancerd on `balancerd.mz.example.com`, and
`dns.subdomains` renames either of them or Grafana's `grafana.mz.example.com`. The example
creates the console and balancerd records, and Grafana's when the observability stack is on, and
never creates or changes the zone itself. The `dns_fqdns` output lists every hostname.

With `letsencrypt` set, cert-manager answers DNS-01 challenges in the zone as a Google service
account that may change records in that zone only. The console, balancerd and Grafana certificates come
from Let's Encrypt, and the internal ones stay self-signed. Grafana serves its certificate itself, over HTTPS on port 443. The issuer starts on Let's Encrypt
staging, whose certificates neither browsers nor the monitoring stack's scrape of Grafana trust. Once `kubectl get certificates -A` shows
every certificate ready, set `acme_server_prod = true` in `letsencrypt` and apply again. The
issuer's name changes with it, so cert-manager reissues the certificates from production.

With `internal_load_balancer = true`, the default, the records point at internal addresses, so
the names resolve publicly but answer only inside the network. Let's Encrypt works either way,
because DNS-01 never connects to the load balancers.

---

### Step 2: Deploy Materialize

Run the usual Terraform workflow:

```bash
terraform init
terraform apply
```

---

### Step 3: Accessing Materialize

#### Security Model
This deployment implements a secure access model:
- **Public Access**: Only allowed via the GCP Load Balancer.
- **Direct Node Access**: **BLOCKED**. The GKE nodes are in private subnets and only accept traffic from within the VPC.

#### Access Methods

**If using a public (external) Load Balancer:**

Both SQL and Console are available via the public Load Balancer:

- **SQL Access**: Connect using any PostgreSQL-compatible client pointing to the Load Balancer's IP on port **6875**
- **Console Access**: Access the Materialize Console via the Load Balancer's IP on port **8080**

To get the Load Balancer IP:
```bash
kubectl get svc -n materialize-environment -o jsonpath='{.items[?(@.spec.type=="LoadBalancer")].status.loadBalancer.ingress[0].ip}'
```

**If using a private (internal) Load Balancer:**

Use Kubernetes port-forwarding for both SQL and Console. `kubectl port-forward` creates a TCP tunnel that preserves the underlying protocol (pgwire for SQL, HTTP for Console):

- **SQL Access**:
```bash
# Forward local port 6875 to the Materialize balancerd service
kubectl port-forward svc/mz<resource-id>-balancerd 6875:6875 -n materialize-environment
```
Then connect your PostgreSQL client to `localhost:6875`. The pgwire protocol is preserved through the TCP tunnel.

- **Console Access**:
```bash
# Forward local port 8080 to the Materialize console service
kubectl port-forward svc/mz<resource-id>-console 8080:8080 -n materialize-environment
```
Then open your browser to `http://localhost:8080`. HTTP traffic is preserved through the TCP tunnel.

**Note on Load Balancer Layer 4 operation:**
The Load Balancer operates at Layer 4 (TCP), forwarding connections without interpreting application-layer protocols. This works correctly for both pgwire (port 6875) and HTTP console access (port 8080), as both protocols run over TCP.

---

### Step 4: Accessing Grafana

Grafana is deployed in the `monitoring` namespace with pre-configured Materialize dashboards.

Its own state — users, service accounts and tokens, annotations, and dashboard versions created through the UI — is kept in a dedicated `db-f1-micro` Cloud SQL instance, provisioned whenever `enable_observability` is on. It is part of the `monitoring` module block; set `grafana_database = null` there to skip it and accept losing that state on every pod restart.

Grafana also gets a GCP load balancer whenever `enable_observability` is on — internal by default, following the same `internal_load_balancer` and `ingress_cidr_blocks` variables as the Materialize load balancers. Read its address from the Service, or set `grafana_host` so Grafana's own links are correct too. The port-forward below works regardless. With a hostname, from `grafana_host` or `dns`, Grafana serves HTTPS on port 443 with a certificate from the console's issuer.

#### Port Forwarding

```bash
kubectl port-forward svc/grafana 3000:80 -n monitoring
```

Then open [http://localhost:3000](http://localhost:3000) in your browser.

With a hostname set, Grafana serves HTTPS: forward `3000:443` instead and open https://localhost:3000, accepting the certificate warning, because the certificate names Grafana's hostname rather than localhost.

#### Login Credentials

- **Username:** `admin`
- **Password:** Retrieve from Terraform output:

```bash
terraform output -raw grafana_admin_password
```

#### Pre-configured Dashboards

Dashboards are delivered by grafana-operator from the released chart, as `GrafanaManifest` resources rather than files copied into this repository — so they track the chart version rather than drifting from it.

The current set is the **Environment Overview** (`env-top`). Confirm it landed:

```bash
kubectl --namespace monitoring get grafanamanifest,grafanadatasource
```

Helm does not wait for this: it waits for the operator's Deployment, and pushing the content into Grafana happens afterwards and can fail on its own.

See the [dashboard documentation](https://materializeinc.github.io/materialize-monitoring/dashboards/) for what each one covers.

---

## Observability Resource Sizing

The monitoring stack is sized by a **profile** rather than by per-component variables. The chart's defaults target a medium deployment; `sizing = "small"` and `sizing = "large"` are deltas from it.

```hcl
module "monitoring" {
  # ...
  sizing = "small"
}
```

Sizing is driven by ingest throughput and stream cardinality, not by stored volume — object storage grows on its own and is managed by retention rather than by provisioning. For the throughput envelope each tier assumes, and for what to scale when queries feel slow, see [Production Best Practices](https://materializeinc.github.io/materialize-monitoring/operating/production-best-practices/).

Note that the stack runs more components than the single Prometheus it replaces — microservice Loki, Thanos, Grafana, Alertmanager, kube-state-metrics, and two Alloy roles — so the generic node pool may need to grow before the first apply schedules cleanly.

## Notes

* You can customize each module independently.
* To reduce cost in your demo environment, you can tweak machine types and database tiers in `main.tf`.
* Don't forget to destroy resources when finished:

```bash
terraform destroy
```
