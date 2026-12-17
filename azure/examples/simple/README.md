# Example: Simple Materialize Deployment on Azure

This example demonstrates how to deploy a complete Materialize environment on Azure using the modular Terraform setup from this repository.

---

## What Gets Created

This example provisions the following infrastructure:

### Resource Group
- **Resource Group**: New resource group to contain all resources

### Networking
- **Virtual Network**: 10.0.0.0/16 address space
- **AKS Subnet**: 10.0.0.0/20 with NAT Gateway association and service endpoints for Storage and SQL
- **PostgreSQL Subnet**: 10.0.16.0/24 delegated to PostgreSQL Flexible Server
- **NAT Gateway**: Standard SKU with static public IP for outbound connectivity
- **Private DNS Zone**: For PostgreSQL private endpoint resolution with VNet link

### Compute
- **AKS Cluster**: Version 1.35 with Cilium networking (network plugin: azure, data plane: cilium, policy: cilium)
- **Default Node Pool**: 2 Standard_D4ps_v6 VMs, labeled for generic workloads
- **Node Auto Provisioning**: AKS's managed Karpenter adds nodes from two NodePools
  - `generic`: Standard_D4ps_v6 VMs for generic workloads that don't fit on the default node pool
  - `materialize`: Standard_E4pds_v6 VMs with a 100GB managed OS disk and swap on the local NVMe disk, dedicated taints for Materialize workloads
- **Managed Identities**:
  - AKS cluster identity: Used by AKS control plane to provision Azure resources (creating load balancers when Materialize LoadBalancer services are created, managing network interfaces)
  - Workload identity: Used by Materialize pods for secure, passwordless authentication to Azure Storage (no storage account keys stored in cluster)

### Database
- **Azure PostgreSQL Flexible Server**: Version 18
- **SKU**: GP_Standard_D2ds_v5 (2 vCores, 8GB memory)
- **Storage**: 32GB with 7-day backup retention
- **Network Access**: Public Network Access is disabled, Private access only (no public endpoint)
- **Database**: `materialize` database pre-created

### Storage
- **Storage Account**: Premium BlockBlobStorage with LRS replication for Materialize persistence
- **Container**: `materialize` blob container
- **Access Control**: Workload Identity federation for Kubernetes service account (passwordless authentication via OIDC)
- **Network Access**: Currently allows all traffic (production deployments should restrict to AKS subnet only traffic)

### Kubernetes Add-ons
- **cert-manager**: Certificate management controller for Kubernetes that automates TLS certificate provisioning and renewal
- **Self-signed ClusterIssuer**: Provides self-signed TLS certificates for Materialize instance internal communication (balancerd, console). Used by the Materialize instance for secure inter-component communication.

### Materialize
- **Operator**: Materialize Kubernetes operator
- **Instance**: Single Materialize instance in `materialize-environment` namespace
- **Load Balancers**: Internal Azure Load Balancers for Materialize access

---

## Required Features

Your Azure subscription needs certain features enabled.


```bash
# Enable the API Server VNet Integration preview feature:
# This allows the AKS API server to be placed inside your VNet for enhanced security
az feature register \
  --namespace Microsoft.ContainerService \
  --name EnableAPIServerVnetIntegrationPreview

# Check the status of the required feature:
az feature show \
  --namespace Microsoft.ContainerService \
  --name EnableAPIServerVnetIntegrationPreview
```
- Reference: https://learn.microsoft.com/en-us/azure/aks/api-server-vnet-integration#prerequisites
---

## Getting Started

### Step 1: Set Required Variables

Before running Terraform, create a `terraform.tfvars` file with the following variables:

```hcl
subscription_id     = "12345678-1234-1234-1234-123456789012"
resource_group_name = "materialize-demo-rg"
name_prefix         = "simple-demo"
location            = "westus2"
license_key         = "your-materialize-license-key"  # Optional: Get from https://materialize.com/self-managed/
tags = {
  environment = "demo"
}
```

**Required Variables:**
- `subscription_id`: Azure subscription ID
- `resource_group_name`: Name for the resource group (will be created)
- `name_prefix`: Prefix for all resource names
- `location`: Azure region for deployment
- `tags`: Map of tags to apply to resources
- `license_key`: Materialize license key

**Optional Variables:**
- `k8s_apiserver_authorized_networks` defaults to `["0.0.0.0/0"]`. An explicit `null` or `[]` allows only the cluster's NAT gateway. Include your own CIDR if you run Terraform from outside the cluster.
- `ingress_cidr_blocks`: List of CIDR blocks allowed to reach the Load Balancer (defaults to `["0.0.0.0/0"]`)
- `ingress_cidr_blocks_by_service`: Per-service allowlists that replace `ingress_cidr_blocks` for one group of load balancers (defaults to `{}`, so every group uses `ingress_cidr_blocks`). `console` covers the console, `balancerd` covers pgwire (6875) and the HTTP API (6876), and `grafana` covers Grafana. For example, `{ console = ["203.0.113.0/24"], balancerd = ["198.51.100.10/32"] }` lets an office reach the console while only one host reaches pgwire.
- `internal_load_balancer`: Whether to use an internal load balancer (defaults to `true`)

### Configuring API Server Authorized IP Ranges

To restrict AKS API server access to your IP address:

1. Get your public IP and convert to CIDR:
```bash
MY_IP=$(curl -s https://ipinfo.io/ip)
MY_IP_CIDR="${MY_IP}/32"  # Single IP, or use: whois $MY_IP | grep route
echo $MY_IP_CIDR
```

2. Add to `terraform.tfvars`:
```hcl
k8s_apiserver_authorized_networks = ["X.X.X.X/X"]  # Replace with your IP from step 1
```

**Note**: Public IP addresses may change since they are allocated by your ISP. These steps should be used in environments where the CIDR is static (e.g., corporate networks with fixed IP ranges, VPN endpoints, or static IP services). For dynamic IP environments, consider using broader CIDR ranges or alternative access methods.

### Configuring Load Balancer Ingress CIDR Blocks

To restrict Load Balancer access to specific IP ranges:

```hcl
ingress_cidr_blocks = ["203.0.113.0/24", "198.51.100.0/24"]
```

### Hostnames and Let's Encrypt from an Azure DNS zone

With an Azure DNS zone, the example can put the console and balancerd on hostnames in it and get
publicly trusted certificates for them from Let's Encrypt:

```hcl
dns = {
  zone_name                = "example.com"
  zone_resource_group_name = "dns-zones"       # in the subscription the azurerm provider uses
  stem_domain              = "mz.example.com"  # defaults to the zone's domain
  letsencrypt = {
    acme_email = "platform-team@example.com"
  }
}
```

The console answers on `mz.example.com` and balancerd on `balancerd.mz.example.com`, and
`dns.subdomains` renames either of them or Grafana's `grafana.mz.example.com`. The example
creates the console and balancerd records, and Grafana's when the observability stack is on, and
never creates or changes the zone itself. The `dns_fqdns` output lists every hostname.

With `letsencrypt` set, cert-manager answers DNS-01 challenges in the zone as
a managed identity, through Azure Workload Identity, with DNS Zone Contributor on that zone only. The console, balancerd and Grafana certificates come from Let's Encrypt, and the
internal ones stay self-signed. Grafana serves its certificate itself, over HTTPS on port 443. The issuer starts on Let's Encrypt staging, whose certificates neither browsers nor the monitoring stack's scrape of Grafana trust. Once
`kubectl get certificates -A` shows every certificate ready, set `acme_server_prod = true` in
`letsencrypt` and apply again. The issuer's name changes with it, so cert-manager reissues the
certificates from production.

With `internal_load_balancer = true`, the default, the records point at internal addresses, so the names resolve
publicly but answer only inside the network. Let's Encrypt works either way, because DNS-01
never connects to the load balancers.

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
- **Public Access**: Only allowed via the Azure Load Balancer.
- **Direct Node Access**: **BLOCKED**. The AKS nodes are in private subnets and only accept traffic from within the VNet.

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

Its own state — users, service accounts and tokens, annotations, and dashboard versions created through the UI — is kept in a dedicated `B_Standard_B1ms` PostgreSQL Flexible Server, provisioned whenever `enable_observability` is on. It is part of the `monitoring` module block; set `grafana_database = null` there to skip it and accept losing that state on every pod restart.

Grafana also gets an Azure load balancer whenever `enable_observability` is on — internal by default, following the same `internal_load_balancer` and `ingress_cidr_blocks` variables as the Materialize load balancers. Read its address from the Service, or set `grafana_host` so Grafana's own links are correct too. The port-forward below works regardless. With a hostname, from `grafana_host` or `dns`, Grafana serves HTTPS on port 443 with a certificate from the console's issuer.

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
* To reduce cost in your demo environment, you can tweak VM sizes and database tiers in `main.tf`.
* Don't forget to destroy resources when finished:

```bash
terraform destroy
```
