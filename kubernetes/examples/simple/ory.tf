# Optional Ory identity stack: Kratos, Hydra, the selfservice UI and Polis,
# turned on with enable_ory. Its Services are ClusterIP and its hostnames are
# those Services' in-cluster names, so it is reachable only from inside the
# cluster; put your own ingress or load balancer in front to sign in from a
# browser. Materialize keeps password authentication unless
# ory_materialize_oidc is set.

locals {
  ory_namespace = "ory"

  # The ory-stack module names its Services <role>-lb, whatever their type.
  ory_hosts = {
    hydra  = "hydra-public-lb.${local.ory_namespace}.svc.cluster.local"
    kratos = "kratos-public-lb.${local.ory_namespace}.svc.cluster.local"
    ui     = "ory-selfservice-ui-lb.${local.ory_namespace}.svc.cluster.local"
    polis  = "polis-public-lb.${local.ory_namespace}.svc.cluster.local"
  }

  # The audience Materialize accepts in Ory's tokens, and the claim it takes
  # the role from.
  ory_oidc_audience = ["materialize"]
  ory_oidc_claim    = "sub"

  # Holds the cluster CA, which signs Hydra's certificate, for Materialize to
  # trust when it fetches Hydra's keys.
  ory_trust_bundle_secret = "ory-trust-bundle"

  # Hydra's issuer, as module.ory's hydra_external_url gives it. Built here
  # because the Ory module already takes inputs from the instance.
  ory_hydra_issuer = "https://${local.ory_hosts.hydra}"

  materialize_oidc_parameters = var.ory_materialize_oidc ? {
    oidc_issuer               = local.ory_hydra_issuer
    oidc_audience             = jsonencode(local.ory_oidc_audience)
    oidc_authentication_claim = local.ory_oidc_claim
  } : {}
}

# cert-manager writes the issuing CA into every certificate Secret as ca.crt,
# and keeps it current when the CA rotates. Only that key is mounted into
# Materialize's pods, not this certificate's own key.
resource "kubectl_manifest" "ory_trust_bundle" {
  count = var.ory_materialize_oidc ? 1 : 0

  yaml_body = jsonencode({
    apiVersion = "cert-manager.io/v1"
    kind       = "Certificate"
    metadata = {
      name      = local.ory_trust_bundle_secret
      namespace = module.materialize_instance.instance_namespace
    }
    spec = {
      commonName = local.ory_trust_bundle_secret
      secretName = local.ory_trust_bundle_secret
      issuerRef = {
        name = module.self_signed_cluster_issuer.issuer_name
        kind = "ClusterIssuer"
      }
    }
  })

  # The instance module creates the namespace.
  depends_on = [module.materialize_instance]
}

module "ory" {
  source = "../../modules/ory-stack"
  count  = var.enable_ory ? 1 : 0

  namespace    = local.ory_namespace
  service_type = "ClusterIP"

  hydra_fqdn  = local.ory_hosts.hydra
  kratos_fqdn = local.ory_hosts.kratos
  ui_fqdn     = local.ory_hosts.ui
  # Kratos and the selfservice UI are on different hosts, so their cookies
  # need a domain that covers both.
  kratos_cookie_domain = "${local.ory_namespace}.svc.cluster.local"

  kratos_dsn = var.ory_kratos_dsn
  hydra_dsn  = var.ory_hydra_dsn

  enable_polis = var.ory_enable_polis
  polis_fqdn   = var.ory_enable_polis ? local.ory_hosts.polis : null
  polis_dsn    = var.ory_enable_polis ? var.ory_polis_dsn : null

  polis_sign_in_only = var.ory_polis_sign_in_only

  license_key_jwt = var.license_key

  cert_issuer_ref = {
    name = module.self_signed_cluster_issuer.issuer_name
    kind = "ClusterIssuer"
  }
  cert_issuer_signs_cluster_local = true

  # Registers the OAuth2 client the Materialize console would sign in with.
  oauth2_client_audience   = local.ory_oidc_audience
  materialize_namespace    = module.materialize_instance.instance_namespace
  materialize_console_fqdn = "mz${module.materialize_instance.instance_resource_id}-console.${module.materialize_instance.instance_namespace}.svc.cluster.local"

  depends_on = [module.self_signed_cluster_issuer]
}
