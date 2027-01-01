locals {
  # On by default wherever the selfservice UI runs (see the variable).
  selfservice_ui_token_hook_enabled = coalesce(var.selfservice_ui_token_hook_enabled, var.deploy_selfservice_ui)

  # When set, the module creates the OAuth2 client CRD and admits the materialize
  # namespace to Hydra's public listener. Null skips Materialize integration.
  wire_materialize = var.materialize_namespace != null

  # Namespaces admitted to Hydra's public listener: materialize_namespace, and
  # any namespace matching materialize_namespace_labels.
  admit_materialize = local.wire_materialize || length(var.materialize_namespace_labels) > 0

  # Every browser origin the console is served on: the primary FQDN plus any
  # extras (e.g. a VPN or tailnet hostname fronting the same pods). Feeds the
  # OAuth2 redirect URIs, post-logout URIs, and Hydra CORS, so sign-in works
  # from each origin.
  materialize_console_fqdns = concat(
    var.materialize_console_fqdn != null ? [var.materialize_console_fqdn] : [],
    var.materialize_console_extra_fqdns,
  )

  # Polis is optional and gated by var.enable_polis.
  wire_polis = var.enable_polis

  # Whether Polis's public hostname goes through the reverse proxy below,
  # which passes only the sign-in paths.
  proxy_polis = local.wire_polis && var.polis_sign_in_only

  # The lb_* inputs only apply to LoadBalancer Services.
  load_balancer = var.service_type == "LoadBalancer"

  # Hostname portion of var.oel_registry (everything before the first '/').
  # Used as the dockerconfigjson auths key on the imagePullSecret, and as the
  # image.registry / chart_registry for Polis (whose chart takes registry and
  # repository as separate fields).
  oel_registry_host = split("/", var.oel_registry)[0]

  # Full image and chart repository paths for Polis, derived from oel_registry.
  # The Polis chart takes image.registry and image.repository separately, so we
  # split the host off before passing them through.
  polis_image_full       = "${var.oel_registry}/ory-enterprise-polis/polis-oel"
  polis_image_repository = trimprefix(local.polis_image_full, "${local.oel_registry_host}/")
  polis_chart_full       = "${var.oel_registry}/helm-oel-polis/polis-oel"
  polis_chart_repository = trimprefix(local.polis_chart_full, "${local.oel_registry_host}/")

  # When set, Hydra and Kratos sit behind one hostname under path prefixes, served
  # by the reverse proxy defined below (it terminates TLS, so the services run
  # plain HTTP in-cluster). The selfservice UI keeps its own hostname even in this
  # mode (its static assets are root-mounted and cannot be served under a path
  # prefix), and Polis always keeps its own hostname for the IdP SAML POST.
  #
  # Example, single_domain_fqdn = "ory.example.com":
  #   hydra_external_url  = https://ory.example.com/hydra
  #   kratos_external_url = https://ory.example.com/kratos
  #   ui_external_url     = https://<ui_fqdn>  (own hostname, or the console URL)
  # Unset (the default, per-service hostnames):
  #   hydra_external_url  = https://<hydra_fqdn>
  #   kratos_external_url = https://<kratos_fqdn>
  #   ui_external_url     = https://<ui_fqdn>  (or the console URL)
  single_domain_enabled = var.single_domain_fqdn != null

  # In single-domain mode the reverse proxy terminates TLS for Hydra and Kratos,
  # so they serve plain HTTP in-cluster (no per-service TLS cert). Single-domain
  # is the only mode where a TLS-terminating proxy fronts them, so this is derived
  # from the toggle rather than exposed as a separate input.
  tls_terminated_by_proxy = local.single_domain_enabled

  # External URLs the browser (and Materialize, for OIDC issuer matching) sees.
  # No trailing slash: OIDC issuer comparison downstream is exact-match.
  hydra_external_url  = local.single_domain_enabled ? "https://${var.single_domain_fqdn}/hydra" : "https://${var.hydra_fqdn}"
  kratos_external_url = local.single_domain_enabled ? "https://${var.single_domain_fqdn}/kratos" : "https://${var.kratos_fqdn}"
  # The standalone UI on its own FQDN when deployed (in both modes: its static
  # assets are root-mounted and can't sit under a path prefix), else whatever app
  # hosts the flow pages (e.g. the console). Kratos/Hydra redirect the browser here.
  # In consent-only mode the UI is still deployed and still serves /consent from
  # this URL; only the login page moves elsewhere (var.login_url).
  ui_external_url = (
    var.deploy_selfservice_ui ? "https://${var.ui_fqdn}" :
    var.selfservice_ui_url
  )

  # Consent-only: the selfservice service serves just Hydra's consent endpoint
  # (plus health and, when enabled, the token hook) and another app - typically
  # the Materialize console - owns the login screen, so Hydra and Kratos send
  # the browser to var.login_url instead of the UI's own /login.
  selfservice_ui_consent_only = var.selfservice_ui_mode == "consent-only"
  login_flow_url              = local.selfservice_ui_consent_only ? var.login_url : "${local.ui_external_url}/login"
  polis_external_url          = local.wire_polis ? "https://${var.polis_fqdn}" : null

  # Entries without a client_id are registered in Polis here. The product has
  # a hash of the metadata in it: under a fixed one, Polis keeps the old IdP's
  # connection after a move to another IdP and asks users to choose.
  polis_tenant = "materialize"
  polis_saml_products = {
    for p in var.saml_providers : p.id => "${p.id}-${substr(sha256(p.raw_idp_metadata_xml), 0, 12)}" if p.client_id == null
  }
  polis_saml_connections = {
    for p in var.saml_providers : p.id => {
      tenant               = local.polis_tenant
      product              = local.polis_saml_products[p.id]
      redirect_urls        = ["${local.kratos_external_url}/self-service/methods/saml/callback/${p.id}"]
      default_redirect_url = "${local.kratos_external_url}/self-service/methods/saml/callback/${p.id}"
      raw_idp_metadata_xml = p.raw_idp_metadata_xml
    } if p.client_id == null
  }
  saml_providers = [
    for p in var.saml_providers : p.client_id != null ? p : merge(p, {
      client_id     = "tenant=${local.polis_tenant}&product=${local.polis_saml_products[p.id]}"
      client_secret = one(module.ory_polis[*].client_secret_verifier)
      issuer_url    = local.polis_external_url
      auth_url      = "${local.polis_external_url}/api/oauth/authorize"
      token_url     = "${local.polis_external_url}/api/oauth/token"
    })
  ]

  # Kratos cookies are host-only unless var.kratos_cookie_domain is set, and it
  # must be set whenever a page serving Kratos flows (the UI, or the login page
  # in consent-only mode) is on another host. The UI keeps its own hostname in
  # both modes, so with the UI deployed it always is. No parent domain is
  # derived: every host under it would receive the session cookie.
  kratos_host = lower(local.single_domain_enabled ? var.single_domain_fqdn : var.kratos_fqdn)
  kratos_flow_hosts = distinct([
    for u in [local.login_flow_url, local.ui_external_url] : lower(regex("^[a-zA-Z]+://([^/:?#]+)", u)[0]) if u != null
  ])
  kratos_cookie_domain_required = anytrue([for h in local.kratos_flow_hosts : h != local.kratos_host])
  kratos_cookie_domain_config   = var.kratos_cookie_domain != null ? { domain = var.kratos_cookie_domain } : {}

  # In-cluster admin URL for Hydra. Used by Kratos (oauth2_provider.url) and the
  # selfservice UI (HYDRA_ADMIN_URL). Hardcoded service hostname because the
  # Hydra Helm chart deploys with this canonical service name.
  hydra_admin_internal_url = "http://hydra-admin.${var.namespace}.svc.cluster.local:4445"

  # Public LoadBalancer Service map (Kratos public, Hydra public, selfservice UI,
  # and Polis when enabled). Selectors target the app.kubernetes.io/* labels
  # emitted by the upstream charts. role is the key callers use in lb_overrides,
  # matching the lb_addresses output keys.
  ory_lb_services = merge(
    local.single_domain_enabled ? {} : {
      kratos-public-lb = {
        role         = "kratos"
        app_name     = "kratos"
        app_instance = "kratos"
        target_port  = 4433
      }
      hydra-public-lb = {
        role         = "hydra"
        app_name     = "hydra"
        app_instance = "hydra"
        target_port  = 4444
      }
    },
    var.deploy_selfservice_ui ? {
      ory-selfservice-ui-lb = {
        role = "ui"
        # Still the historical label value: it is part of the UI Deployment's
        # immutable selector, so the ory-selfservice image swap kept it.
        app_name     = "kratos-selfservice-ui-node"
        app_instance = module.ory_selfservice_ui[0].service_name
        target_port  = module.ory_selfservice_ui[0].port
      }
    } : {},
    local.wire_polis ? {
      polis-public-lb = {
        role         = "polis"
        app_name     = local.proxy_polis ? local.single_domain_proxy_name : "polis"
        app_instance = local.proxy_polis ? null : "polis"
        target_port  = local.proxy_polis ? local.polis_proxy_port : 8443
      }
  } : {})

  # cert-manager Certificate map for the browser-facing services. Polis is added
  # when enabled and its cert is mounted into the chart's TLS-terminating nginx
  # sidecar, or into the reverse proxy when that serves it.
  ory_certs = merge(
    local.single_domain_enabled ? {
      single-domain-tls = { fqdn = var.single_domain_fqdn, cluster_svc = null }
      } : {
      hydra-tls  = { fqdn = var.hydra_fqdn, cluster_svc = "hydra-public.${var.namespace}.svc.cluster.local" }
      kratos-tls = { fqdn = var.kratos_fqdn, cluster_svc = "kratos-public.${var.namespace}.svc.cluster.local" }
    },
    var.deploy_selfservice_ui ? {
      # The in-cluster name is what Hydra calls the token hook on (see
      # module.ory_hydra), so it is in the SAN whenever the issuer can sign it.
      ory-selfservice-ui-tls = { fqdn = var.ui_fqdn, cluster_svc = "ory-selfservice-ui.${var.namespace}.svc.cluster.local" }
    } : {},
    local.wire_polis ? {
      polis-tls = { fqdn = var.polis_fqdn, cluster_svc = null, extra_dns = var.polis_extra_dns_names }
  } : {})

  # The Secret each browser-facing service serves its certificate from: the
  # one its Certificate above writes, or var.tls_secret_name for all of them.
  tls_secret_names = {
    for name in ["single-domain-tls", "hydra-tls", "kratos-tls", "ory-selfservice-ui-tls", "polis-tls"] :
    name => coalesce(var.tls_secret_name, name)
  }

  # Baked-in Kratos config that the enterprise setup requires. Callers can
  # override individual keys via var.kratos_helm_values (deep-merged on top).
  kratos_helm_values_baseline = {
    kratos = {
      config = {
        serve = {
          public = {
            base_url = local.kratos_external_url
          }
        }
        cookies = merge(local.kratos_cookie_domain_config, { same_site = "Lax" })
        session = {
          lifespan = "${var.kratos_session_lifespan_seconds}s"
          # Kept on: Kratos also passes it to Hydra as remember, and with it off
          # every authorization forces a fresh IdP sign-in. The lifespan bounds
          # the session and Hydra's remembered sign-in alike.
          cookie = merge(local.kratos_cookie_domain_config, {
            persistent = true
            same_site  = "Lax"
          })
        }
        oauth2_provider = {
          url = local.hydra_admin_internal_url
        }
        selfservice = {
          default_browser_return_url = local.ui_external_url
          # SSO-only: disable local password login/registration and profile
          # self-edits so users cannot set their own traits.
          # OIDC stays enabled, so IdP just-in-time provisioning still works.
          methods = {
            password = { enabled = false }
            profile  = { enabled = false }
            # Pinned off rather than left to Kratos defaults, so a chart or
            # image upgrade can't quietly add a non-SSO way to register or
            # sign in (one-time codes, passkeys, WebAuthn, second factors).
            code          = { enabled = false }
            link          = { enabled = false }
            passkey       = { enabled = false }
            webauthn      = { enabled = false }
            totp          = { enabled = false }
            lookup_secret = { enabled = false }
          }
          flows = {
            # In consent-only mode this points at whatever app serves login
            # (var.login_url). The other flow ui_urls keep pointing at the
            # selfservice UI service: it does not serve them in consent-only
            # mode, but the console will own those pages, and Kratos still
            # wants a URL for each flow.
            login = { ui_url = local.login_flow_url }
            # session hook logs the user in on first registration; without it
            # Hydra consent gets no identity and the JWT has no email claim.
            # Needed per method, so both the OIDC and SAML (Polis) methods carry
            # it, otherwise SAML sign-ins hit the missing-claim login loop.
            registration = {
              ui_url = "${local.ui_external_url}/registration"
              after = {
                oidc = { hooks = [{ hook = "session" }] }
                saml = { hooks = [{ hook = "session" }] }
              }
            }
            # Off by default: the IdP owns credentials and email ownership, so Kratos
            # has no account to recover and no address to verify.
            recovery = {
              enabled = var.kratos_recovery_enabled
              ui_url  = "${local.ui_external_url}/recovery"
            }
            verification = {
              enabled = var.kratos_verification_enabled
              ui_url  = "${local.ui_external_url}/verification"
            }
            settings = { ui_url = "${local.ui_external_url}/settings" }
            error    = { ui_url = "${local.ui_external_url}/error" }
            logout   = { after = { default_browser_return_url = local.ui_external_url } }
          }
        }
        identity = {
          default_schema_id = "default"
          schemas = [
            {
              id  = "default"
              url = "file:///etc/config/identity.default.schema.json"
            }
          ]
        }
      }
    }
  }

  # Dynamic client registration for MCP clients. `enabled` serves
  # POST /oauth2/register. The webfinger URL advertises that endpoint as
  # registration_endpoint in discovery, so MCP clients can find it.
  hydra_dcr_values = var.enable_dynamic_client_registration ? {
    hydra = {
      config = {
        oidc = {
          dynamic_client_registration = {
            enabled = true
          }
        }
        webfinger = {
          oidc_discovery = {
            client_registration_url = "${local.hydra_external_url}/oauth2/register"
          }
        }
      }
    }
  } : {}

  # JWT access tokens so Materialize can validate locally against the JWKS.
  hydra_helm_values_baseline = {
    hydra = {
      config = {
        strategies = {
          access_token = "jwt"
        }
        # Promote email/groups from Hydra's nested `ext` to the access token's
        # top level, where Materialize reads the auth and group claims. Without
        # this, MCP access tokens are rejected (claims stay under ext). Still
        # required with the ory-selfservice image: it is what puts the claims on
        # the token in the first place (see selfservice_ui_claim_metadata_public), this
        # is what lifts them out of ext.
        oauth2 = {
          allowed_top_level_claims = ["email", "groups"]
          # Public clients (the console SPA, self-registered MCP clients) have
          # no secret, so PKCE is the only thing binding an authorization code
          # to the client that asked for it. Enforce it: a leaked code (logs,
          # Referer, history) is otherwise redeemable, refresh token and all.
          # oidc-client-ts, which the console uses, sends PKCE by default, and
          # the MCP spec requires it.
          pkce = {
            enforced_for_public_clients = true
          }
        }
      }
    }
  }
}

# Namespace -------------------------------------------------------------------

resource "kubernetes_namespace" "ory" {
  count = var.create_namespace ? 1 : 0

  metadata {
    name = var.namespace
  }
}

# Image pull secret for the Ory registry proxy --------------------------------

# The proxy validates the license-key JWT, checks the ory entitlement, and
# forwards to Ory's Artifact Registry using Materialize's service account.
# Username is arbitrary; the proxy ignores it. Convention: "jwt".
# Pods need egress to the proxy host AND storage.googleapis.com (the proxy
# returns 307 redirects to signed GCS URLs for blob GETs, which the kubelet
# follows directly).
resource "kubernetes_secret" "ory_oel_registry" {
  metadata {
    name      = var.oel_registry_secret_name
    namespace = var.namespace
  }

  type = "kubernetes.io/dockerconfigjson"

  data = {
    ".dockerconfigjson" = jsonencode({
      auths = {
        (local.oel_registry_host) = {
          auth = base64encode("jwt:${var.license_key_jwt}")
        }
      }
    })
  }

  depends_on = [kubernetes_namespace.ory]
}

# Browser-facing TLS certificates --------------------------------------------

# The optional *.cluster.local SAN is dropped when the customer brings their own
# (potentially public ACME) issuer that can't sign single-label cluster names;
# in that case in-cluster callers route via the public hostname (hairpin NAT
# through the LB; TLS still validates).
#
# None are requested when var.tls_secret_name names an existing Secret.
resource "kubectl_manifest" "ory_certificate" {
  for_each = { for name, cert in local.ory_certs : name => cert if var.tls_secret_name == null }

  yaml_body = yamlencode({
    apiVersion = "cert-manager.io/v1"
    kind       = "Certificate"
    metadata = {
      name      = each.key
      namespace = var.namespace
    }
    spec = {
      secretName = each.key
      dnsNames = concat(
        [each.value.fqdn],
        lookup(each.value, "extra_dns", []),
        var.cert_issuer_signs_cluster_local && each.value.cluster_svc != null ? [each.value.cluster_svc] : [],
      )
      issuerRef = var.cert_issuer_ref
    }
  })

  depends_on = [kubernetes_namespace.ory]
}

# Input checks that span several variables ----------------------------------

resource "terraform_data" "input_checks" {
  lifecycle {
    precondition {
      condition     = (var.cert_issuer_ref != null) != (var.tls_secret_name != null)
      error_message = "Set exactly one of cert_issuer_ref and tls_secret_name."
    }
    precondition {
      condition     = var.tls_secret_name == null || !var.cert_issuer_signs_cluster_local
      error_message = "cert_issuer_signs_cluster_local must be false with tls_secret_name: the Secret's certificate is not assumed to cover cluster.local names or to carry a ca.crt, so in-cluster callers use the public hostnames."
    }
    precondition {
      condition     = var.kratos_cookie_domain != null || !local.kratos_cookie_domain_required
      error_message = "kratos_cookie_domain must be set: Kratos is on ${local.kratos_host} but its flow pages are on ${join(", ", local.kratos_flow_hosts)}, and Kratos cookies are host-only without it. Set it to the narrowest domain covering all of them, e.g. one that holds only the Ory hostnames. Every host under that domain receives the Kratos session cookie, so do not use a domain shared with other apps."
    }
    precondition {
      condition = var.kratos_cookie_domain == null || alltrue([
        for h in concat([local.kratos_host], local.kratos_flow_hosts) : h == var.kratos_cookie_domain || endswith(h, ".${coalesce(var.kratos_cookie_domain, "-")}")
      ])
      error_message = "kratos_cookie_domain (${coalesce(var.kratos_cookie_domain, "-")}) must cover Kratos's host and every flow page host: ${join(", ", concat([local.kratos_host], local.kratos_flow_hosts))}."
    }
  }
}

# Ory Kratos -----------------------------------------------------------------

module "ory_kratos" {
  source = "../ory-kratos"

  namespace                   = var.namespace
  enable_service_monitor      = var.enable_service_monitors
  service_monitor_relabelings = local.metrics_proxy_relabelings["kratos"]
  create_namespace            = false
  dsn                         = var.kratos_dsn

  # The token hook reads the last IdP sign-in from expired sessions too.
  cleanup_keep_last_seconds = local.selfservice_ui_token_hook_enabled ? max(21600, var.selfservice_ui_token_hook_max_auth_age_seconds) : 21600

  secrets_default  = var.kratos_secrets_default
  secrets_cookie   = var.kratos_secrets_cookie
  secrets_cipher   = var.kratos_secrets_cipher
  secrets_supplied = var.secrets_supplied

  image_repository   = "${var.oel_registry}/ory-enterprise-kratos/kratos-oel"
  image_tag          = var.oel_image_tag
  image_pull_secrets = [kubernetes_secret.ory_oel_registry.metadata[0].name]

  # Proxy terminates TLS in single-domain mode, so Kratos serves plain HTTP.
  tls_cert_secret_name = local.tls_terminated_by_proxy ? null : local.tls_secret_names["kratos-tls"]

  node_selector = var.node_selector

  identity_schemas = {
    "identity.default.schema.json" = jsonencode({
      "$id"     = "https://schemas.ory.sh/presets/kratos/identity.basic.schema.json"
      "$schema" = "http://json-schema.org/draft-07/schema#"
      title     = "Default Identity Schema"
      type      = "object"
      properties = {
        traits = {
          type = "object"
          properties = {
            # No password identifier: sign-in is SSO only, and an identifier
            # would let a second IdP collide with (and link to) an identity.
            # Recovery and verification addresses only when those flows are on.
            email = merge(
              {
                type   = "string"
                format = "email"
                title  = "Email"
              },
              var.kratos_recovery_enabled || var.kratos_verification_enabled ? {
                "ory.sh/kratos" = merge(
                  var.kratos_recovery_enabled ? { recovery = { via = "email" } } : {},
                  var.kratos_verification_enabled ? { verification = { via = "email" } } : {},
                )
              } : {},
            )
          }
          required = ["email"]
          # A user can submit traits during SSO registration, so refuse any the
          # schema doesn't define rather than store them.
          additionalProperties = false
        }
      }
    })
  }

  helm_values = provider::deepmerge::mergo(local.kratos_helm_values_baseline, var.kratos_helm_values)

  upstream_identity_providers = var.upstream_identity_providers

  saml_providers         = local.saml_providers
  saml_base_redirect_uri = local.kratos_external_url

  depends_on = [
    kubernetes_namespace.ory,
    kubernetes_secret.ory_oel_registry,
    kubectl_manifest.ory_certificate,
  ]
}

# Ory Hydra ------------------------------------------------------------------

module "ory_hydra" {
  source = "../ory-hydra"

  namespace                   = var.namespace
  enable_service_monitor      = var.enable_service_monitors
  service_monitor_relabelings = local.metrics_proxy_relabelings["hydra"]
  create_namespace            = false

  dsn        = var.hydra_dsn
  issuer_url = local.hydra_external_url

  secrets_system   = var.hydra_secrets_system
  secrets_cookie   = var.hydra_secrets_cookie
  secrets_supplied = var.secrets_supplied

  image_repository   = "${var.oel_registry}/ory-enterprise/hydra-oel"
  image_tag          = var.oel_image_tag
  image_pull_secrets = [kubernetes_secret.ory_oel_registry.metadata[0].name]

  # Proxy terminates TLS in single-domain mode, so Hydra serves plain HTTP.
  tls_cert_secret_name = local.tls_terminated_by_proxy ? null : local.tls_secret_names["hydra-tls"]

  cors_allowed_origins = local.wire_materialize ? [for fqdn in local.materialize_console_fqdns : "https://${fqdn}"] : []

  login_url   = local.login_flow_url
  consent_url = "${local.ui_external_url}/consent"
  logout_url  = "${local.ui_external_url}/logout"

  # Hydra calls the token hook server-side, over the UI's own TLS listener (the
  # UI terminates TLS with the ory-selfservice-ui-tls cert), so the URL's host
  # must be in that cert and Hydra must trust its issuer:
  #   - an issuer that signs cluster.local names (the self-signed default) puts
  #     the in-cluster service name in the cert, so Hydra calls that directly
  #     and is given the cert's ca.crt to trust;
  #   - any other issuer only covers the public name, so Hydra has to call that,
  #     through the UI's load balancer, and trusts it through its system roots.
  #     Token issuance then depends on that LB admitting the cluster (see
  #     selfservice_ui_token_hook_enabled). A private CA that cannot sign
  #     cluster.local names needs its root added to Hydra (hydra_helm_values).
  # The ory-hydra module exempts this URL from Hydra's private IP block.
  token_hook = local.selfservice_ui_token_hook_enabled ? {
    url = (
      var.cert_issuer_signs_cluster_local
      ? module.ory_selfservice_ui[0].token_hook_url
      : "https://${var.ui_fqdn}/hooks/token"
    )
    api_key_header = module.ory_selfservice_ui[0].token_hook_api_key_header
    api_key        = module.ory_selfservice_ui[0].token_hook_api_key
    ca_secret_name = var.cert_issuer_signs_cluster_local ? local.tls_secret_names["ory-selfservice-ui-tls"] : null
  } : null

  helm_values = provider::deepmerge::mergo(local.hydra_helm_values_baseline, local.hydra_dcr_values, var.hydra_helm_values)

  node_selector = var.node_selector

  depends_on = [
    module.ory_kratos,
    kubernetes_namespace.ory,
    kubernetes_secret.ory_oel_registry,
    kubectl_manifest.ory_certificate,
  ]
}

# Ory selfservice UI ---------------------------------------------------------

# Sits between Hydra and Kratos. Hydra has no built-in way to authenticate
# users or collect consent; the UI fills both roles. The image is Materialize's
# ory-selfservice (https://github.com/MaterializeInc/ory-selfservice), a drop-in
# replacement for oryd/kratos-selfservice-ui-node that copies identity traits
# onto the issued tokens itself, so no runtime patching of the image is needed.
module "ory_selfservice_ui" {
  source = "../ory-selfservice-ui"
  count  = var.deploy_selfservice_ui ? 1 : 0

  namespace = var.namespace

  # Server-side calls from the UI pod to Kratos's public API. In single-domain
  # mode (plain HTTP in-cluster) or when the issuer signs cluster.local hostnames
  # (self-signed default) we can use the in-cluster service URL directly.
  # Otherwise the cert only covers the external hostname, so we hairpin out
  # through the LB.
  kratos_public_url  = (local.single_domain_enabled || var.cert_issuer_signs_cluster_local) ? module.ory_kratos.public_url : local.kratos_external_url
  kratos_admin_url   = module.ory_kratos.admin_url
  kratos_browser_url = local.kratos_external_url
  hydra_admin_url    = local.hydra_admin_internal_url

  # The UI's own origin, so it never has to trust the request's Host header.
  public_url = local.ui_external_url

  # Scopes Kratos's Domain-less continuity cookie like its session and CSRF
  # cookies, so the IdP callback on Kratos's host sees it.
  kratos_cookie_domain = var.kratos_cookie_domain

  # The UI keeps its own hostname (off the single-domain proxy, since its assets
  # are root-mounted), so it terminates its own TLS in both modes.
  tls_cert_secret_name = local.tls_secret_names["ory-selfservice-ui-tls"]

  # Trust the in-cluster self-signed CA only when the UI's server-side calls to
  # Kratos go over HTTPS: the cluster.local-signing case in per-service mode. In
  # single-domain mode those calls are plain HTTP (see kratos_public_url), so no
  # CA is needed.
  trust_mounted_ca_cert = !local.single_domain_enabled && var.cert_issuer_signs_cluster_local

  # Consent-only mode drops every self-service screen; the consent endpoint,
  # health and the token hook keep working.
  screens_enabled = !local.selfservice_ui_consent_only

  # Claims copied onto the issued tokens: groups from metadata_public (see the
  # Kratos claim mapper), plus any explicitly listed traits. Pairs with Hydra's
  # allowed_top_level_claims (see hydra_helm_values_baseline) so they land
  # top-level rather than under Hydra's ext.
  claim_metadata_public_id_token     = var.selfservice_ui_claim_metadata_public
  claim_metadata_public_access_token = var.selfservice_ui_claim_metadata_public
  claim_traits_id_token              = var.selfservice_ui_claim_traits
  claim_traits_access_token          = var.selfservice_ui_claim_traits

  token_hook_enabled              = local.selfservice_ui_token_hook_enabled
  token_hook_max_auth_age_seconds = var.selfservice_ui_token_hook_max_auth_age_seconds

  log_redact_pii = var.selfservice_ui_log_redact_pii

  dcr_audience_allowlist = var.dcr_audience_allowlist
  dcr_default_audience   = var.dcr_default_audience

  # The screens link only to flows Kratos actually offers; sourced from the
  # same variables that configure Kratos above so the two cannot drift.
  screens_registration_enabled = var.screens_registration_link_enabled
  screens_recovery_enabled     = var.kratos_recovery_enabled
  screens_verification_enabled = var.kratos_verification_enabled

  node_selector = var.node_selector
  extra_env     = var.selfservice_ui_extra_env

  # Unlike Kratos/Hydra/Polis this image is public and comes from Docker Hub,
  # not the OEL registry proxy, so it needs its own override to be mirrorable.
  image_repository = var.selfservice_ui_image_repository

  depends_on = [
    kubectl_manifest.ory_certificate,
  ]
}

# Ory Polis (optional) -------------------------------------------------------

# Polis is a SAML-to-OIDC bridge: it accepts a customer's SAML IdP on one side
# and exposes an OIDC provider on the other. Kratos consumes it through its
# SAML (jackson) method, configured via saml_providers.
#
# Image and chart are both pulled through the Materialize OEL registry proxy
# with the license-key JWT (same auth flow as Kratos/Hydra images). Callers
# can override polis_chart_{registry,repository,oci_*} to pull the chart from
# a different OCI registry if they want to bypass the proxy.
module "ory_polis" {
  count = local.wire_polis ? 1 : 0

  source = "../ory-polis"

  namespace        = var.namespace
  create_namespace = false

  dsn           = var.polis_dsn
  external_url  = local.polis_external_url
  saml_audience = var.polis_saml_audience

  saml_connections = local.polis_saml_connections

  chart_registry        = var.polis_chart_registry != null ? var.polis_chart_registry : local.oel_registry_host
  chart_repository      = var.polis_chart_repository != null ? var.polis_chart_repository : local.polis_chart_repository
  chart_version         = var.polis_chart_version
  oci_registry_username = var.polis_chart_oci_username
  oci_registry_password = var.polis_chart_oci_password != null ? var.polis_chart_oci_password : var.license_key_jwt

  image_registry     = local.oel_registry_host
  image_repository   = local.polis_image_repository
  image_tag          = var.polis_oel_image_tag
  image_pull_secrets = [kubernetes_secret.ory_oel_registry.metadata[0].name]

  admin_api_keys         = var.polis_admin_api_keys
  nextauth_secret        = var.polis_nextauth_secret
  db_encryption_key      = var.polis_db_encryption_key
  client_secret_verifier = var.polis_client_secret_verifier
  secrets_supplied       = var.secrets_supplied

  # Secret consumed by the chart's TLS-terminating nginx sidecar: the one the
  # polis-tls Certificate in ory_certs writes, or var.tls_secret_name. Null
  # drops the sidecar, since the reverse proxy then terminates TLS.
  tls_secret_name = local.proxy_polis ? null : local.tls_secret_names["polis-tls"]

  node_selector = var.node_selector

  helm_values = var.polis_helm_values

  depends_on = [
    kubernetes_namespace.ory,
    kubernetes_secret.ory_oel_registry,
    kubectl_manifest.ory_certificate["polis-tls"],
  ]
}

# Public LoadBalancers (Kratos public, Hydra public, selfservice UI, Polis) --

resource "kubernetes_service_v1" "ory_lb" {
  for_each = local.ory_lb_services

  metadata {
    name        = each.key
    namespace   = var.namespace
    annotations = merge(var.lb_annotations, try(var.lb_overrides[each.value.role].annotations, {}))
  }

  spec {
    type                    = var.service_type
    load_balancer_class     = local.load_balancer ? var.lb_load_balancer_class : null
    external_traffic_policy = local.load_balancer ? var.lb_external_traffic_policy : null
    # Enforced by the cloud controller in the provider firewall, so it applies
    # even when the cluster datapath ignores NetworkPolicy (see lb_source_cidrs).
    load_balancer_source_ranges = local.load_balancer ? try(var.lb_overrides[each.value.role].source_ranges, null) : null
    # Pin a reserved static IP, e.g. so a firewalled public LB (Polis) has a
    # stable address to allowlist. Null lets the cloud assign an ephemeral one.
    load_balancer_ip = local.load_balancer ? try(var.lb_overrides[each.value.role].load_balancer_ip, null) : null

    selector = merge(
      { "app.kubernetes.io/name" = each.value.app_name },
      each.value.app_instance != null ? { "app.kubernetes.io/instance" = each.value.app_instance } : {},
    )

    port {
      name        = "https"
      port        = 443
      target_port = each.value.target_port
      protocol    = "TCP"
    }
  }

  wait_for_load_balancer = local.load_balancer

  lifecycle {
    ignore_changes = [
      metadata[0].annotations["networking.gke.io/target-pool"],
      metadata[0].annotations["cloud.google.com/neg"],
    ]
  }

  depends_on = [
    module.ory_kratos,
    module.ory_hydra,
    module.ory_polis,
    kubernetes_deployment_v1.single_domain_proxy,
  ]
}

# -----------------------------------------------------------------------------
# Materialize integration (gated by var.materialize_namespace)
# -----------------------------------------------------------------------------

# OAuth2Client CRD: Hydra Maester watches for these and creates/manages the
# OAuth2 client via Hydra's admin API. The Secret named here is populated by
# Hydra Maester with the generated client_id and client_secret.
resource "kubectl_manifest" "materialize_oauth2_client" {
  count = local.wire_materialize ? 1 : 0

  yaml_body = yamlencode({
    apiVersion = "hydra.ory.sh/v1alpha1"
    kind       = "OAuth2Client"
    metadata = {
      name      = var.oauth2_client_name
      namespace = var.namespace
    }
    spec = {
      clientName = "Materialize"
      grantTypes = [
        "authorization_code",
        "refresh_token",
      ]
      responseTypes = ["code", "id_token"]
      scope         = var.oauth2_client_scope
      audience      = var.oauth2_client_audience
      redirectUris  = [for fqdn in local.materialize_console_fqdns : "https://${fqdn}/auth/callback"]
      # The console sends /account/login as post_logout_redirect_uri; Hydra
      # rejects sign-out unless it is registered here.
      postLogoutRedirectUris = var.oauth2_client_post_logout_redirect_uris != null ? var.oauth2_client_post_logout_redirect_uris : flatten([
        for fqdn in local.materialize_console_fqdns : ["https://${fqdn}/", "https://${fqdn}/account/login"]
      ])
      # First-party client: no consent page. Hydra still calls the consent
      # endpoint, which adds email/groups (see selfservice_ui_claim_metadata_public).
      skipConsent = true
      # Public SPA client. No secret; PKCE on the console side.
      secretName              = var.oauth2_client_name
      tokenEndpointAuthMethod = "none"
      # Marks this client as operator-managed. ory-selfservice
      # treats any client without it as self-registered and grants it only
      # DCR_AUDIENCE_ALLOWLIST audiences, so without the marker the console
      # would lose its audience. Dynamic client registration cannot set
      # metadata, and Maester only honors OAuth2Clients in this namespace.
      metadata = {
        materialize_managed = true
      }
    }
  })

  # Maester adds finalizer.ory.hydra.sh and is the only thing that clears it, so
  # wait = true blocks this delete (foreground) until it does, and depends_on
  # keeps Maester alive until then, otherwise the ory namespace hangs in
  # Terminating. If Maester is already dead, clear it by hand and re-destroy:
  #   kubectl -n <ns> patch oauth2client <name> --type=merge -p '{"metadata":{"finalizers":[]}}'
  wait = true

  timeouts {
    delete = "5m"
  }

  depends_on = [module.ory_hydra]
}

# Read back the Hydra-Maester-populated client credentials so the caller can
# wire client_id into Materialize's system_parameters.
data "kubernetes_secret_v1" "oauth2_client" {
  count = local.wire_materialize ? 1 : 0

  metadata {
    name      = var.oauth2_client_name
    namespace = var.namespace
  }

  depends_on = [kubectl_manifest.materialize_oauth2_client]
}

# Network policies ------------------------------------------------------------
#
# Every Ory pod is isolated for ingress, and each listener is opened only to
# the callers it needs. The materialize -> ory egress policy is owned by the
# materialize-instance module (it lives in the materialize namespace).

locals {
  # Pod labels the policies select on, as set by the charts and modules.
  kratos_pod_labels         = { "app.kubernetes.io/name" = "kratos", "app.kubernetes.io/instance" = "kratos" }
  hydra_pod_labels          = { "app.kubernetes.io/name" = "hydra", "app.kubernetes.io/instance" = "hydra" }
  kratos_courier_pod_labels = { "app.kubernetes.io/name" = "kratos-courier", "app.kubernetes.io/instance" = "kratos" }
  hydra_maester_pod_labels  = module.ory_hydra.maester_pod_labels
  ui_pod_labels = var.deploy_selfservice_ui ? {
    "app.kubernetes.io/name"     = "kratos-selfservice-ui-node"
    "app.kubernetes.io/instance" = module.ory_selfservice_ui[0].service_name
  } : null
  polis_pod_labels               = { "app.kubernetes.io/name" = "polis", "app.kubernetes.io/instance" = "polis" }
  single_domain_proxy_pod_labels = { "app.kubernetes.io/name" = local.single_domain_proxy_name }

  # Public listeners. Every Ory pod may call them; external (the LB source
  # CIDRs) and materialize (the Materialize namespace) add those sources.
  ory_public_listeners = merge(
    {
      kratos = { pod_labels = local.kratos_pod_labels, port = 4433, external = !local.single_domain_enabled, materialize = false }
      # Materialize fetches OIDC discovery and the JWKS here, or through the
      # single-domain proxy when that is on.
      hydra = { pod_labels = local.hydra_pod_labels, port = 4444, external = !local.single_domain_enabled, materialize = local.admit_materialize }
    },
    var.deploy_selfservice_ui ? {
      selfservice-ui = { pod_labels = local.ui_pod_labels, port = module.ory_selfservice_ui[0].port, external = true, materialize = false }
    } : {},
    # Polis serves its admin API and SCIM endpoint here too, so it is kept
    # apart from the Materialize namespace, and from the load balancer when the
    # reverse proxy fronts it.
    local.wire_polis ? {
      polis = { pod_labels = local.polis_pod_labels, port = local.proxy_polis ? 5225 : 8443, external = !local.proxy_polis, materialize = false }
    } : {},
    local.proxy_polis ? {
      polis-proxy = { pod_labels = local.single_domain_proxy_pod_labels, port = local.polis_proxy_port, external = true, materialize = false }
    } : {},
    local.single_domain_enabled ? {
      single-domain-proxy = { pod_labels = local.single_domain_proxy_pod_labels, port = 8443, external = true, materialize = local.admit_materialize }
    } : {},
  )

  # Admin listeners, which have no authentication of their own: Kratos's
  # identities and sessions, Hydra's OAuth2 clients, login/consent and signing
  # keys. Open only to the pods that call them.
  ory_admin_listeners = {
    kratos = {
      pod_labels = local.kratos_pod_labels
      port       = 4434
      clients = concat(
        var.deploy_selfservice_ui ? [local.ui_pod_labels] : [],
        var.enable_service_monitors ? [local.metrics_proxy_pod_labels] : [],
      )
    }
    # The courier serves only metrics on 4434, but the chart's ServiceMonitor
    # for it shares Kratos's relabelings, so it is scraped through the proxy too.
    kratos-courier = {
      pod_labels = local.kratos_courier_pod_labels
      port       = 4434
      clients    = var.enable_service_monitors ? [local.metrics_proxy_pod_labels] : []
    }
    hydra = {
      pod_labels = local.hydra_pod_labels
      port       = 4445
      # Kratos accepts Hydra login requests (oauth2_provider), Maester syncs
      # OAuth2Clients, and the UI accepts login, consent and logout.
      clients = concat(
        [local.kratos_pod_labels, local.hydra_maester_pod_labels],
        var.deploy_selfservice_ui ? [local.ui_pod_labels] : [],
        var.enable_service_monitors ? [local.metrics_proxy_pod_labels] : [],
      )
    }
  }
}

# Pods no policy below admits (jobs, Maester) take no ingress.
resource "kubernetes_network_policy_v1" "ory_default_deny_ingress" {
  metadata {
    name      = "default-deny-ingress"
    namespace = var.namespace
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress"]
  }

  depends_on = [kubernetes_namespace.ory]
}

resource "kubernetes_network_policy_v1" "ory_public_ingress" {
  for_each = local.ory_public_listeners

  metadata {
    name      = "allow-${each.key}-ingress"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = each.value.pod_labels
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.namespace
          }
        }
      }

      dynamic "from" {
        for_each = each.value.materialize && local.wire_materialize ? [var.materialize_namespace] : []
        content {
          namespace_selector {
            match_labels = {
              "kubernetes.io/metadata.name" = from.value
            }
          }
        }
      }

      dynamic "from" {
        for_each = each.value.materialize && length(var.materialize_namespace_labels) > 0 ? [var.materialize_namespace_labels] : []
        content {
          namespace_selector {
            match_labels = from.value
          }
        }
      }

      dynamic "from" {
        for_each = each.value.external ? var.lb_source_cidrs : []
        content {
          ip_block {
            cidr = from.value
          }
        }
      }

      ports {
        protocol = "TCP"
        port     = each.value.port
      }
    }
  }

  depends_on = [kubernetes_namespace.ory]
}

resource "kubernetes_network_policy_v1" "ory_admin_ingress" {
  for_each = { for k, v in local.ory_admin_listeners : k => v if length(v.clients) > 0 }

  metadata {
    name      = "allow-${each.key}-admin-ingress"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = each.value.pod_labels
    }
    policy_types = ["Ingress"]

    ingress {
      dynamic "from" {
        for_each = each.value.clients
        content {
          pod_selector {
            match_labels = from.value
          }
        }
      }

      ports {
        protocol = "TCP"
        port     = each.value.port
      }
    }
  }

  depends_on = [kubernetes_namespace.ory]
}

# Reverse proxy (optional) ---------------------------------------------------
#
# When var.single_domain_fqdn is set, this pingap proxy fronts Hydra and Kratos
# on one hostname under path prefixes (/hydra, /kratos), terminating TLS with one
# cert. The selfservice UI keeps its own hostname (its assets are root-mounted, so
# it can't run under a path prefix). Pingap (a Rust reverse proxy) over nginx
# because it picks up a renewed certificate without a restart.
#
# With var.polis_sign_in_only it also fronts Polis, on a port of its own: each
# port has its own load balancer and allowed ranges, so a caller let in by one
# can't reach the other's service by changing the hostname.

locals {
  single_domain_proxy_name = "ory-single-domain-proxy"
  proxy_enabled            = local.single_domain_enabled || local.proxy_polis
  polis_proxy_port         = 8444
  proxy_ports = merge(
    local.single_domain_enabled ? { https = 8443 } : {},
    local.proxy_polis ? { polis-https = local.polis_proxy_port } : {},
  )

  # One entry per Secret: both hostnames share one with var.tls_secret_name.
  proxy_tls_secrets = distinct(concat(
    local.single_domain_enabled ? [local.tls_secret_names["single-domain-tls"]] : [],
    local.proxy_polis ? [local.tls_secret_names["polis-tls"]] : [],
  ))

  # What a SAML sign-in uses, from the browser and from Kratos. Matched exactly
  # rather than by prefix, so a path like /api/oauth/../v1/sso can't reach the
  # admin API.
  polis_sign_in_paths = concat([for path in [
    "/.well-known/openid-configuration",
    "/.well-known/sp-metadata",
    "/api/oauth/authorize",
    "/api/oauth/oidc",
    "/api/oauth/saml",
    "/api/oauth/token",
    "/api/oauth/userinfo",
    "/error",
    "/idp/select",
    "/oauth/jwks",
    ] : "=${path}"], [
    # The scripts /idp/select needs. No segment can start with a dot.
    "~^/_next/static(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)+$",
  ])

  single_domain_pingap_conf = join("\n", concat(
    [local.pingap_base_conf],
    local.pingap_certificates_conf,
    local.single_domain_enabled ? [local.pingap_hydra_kratos_conf] : [],
    local.proxy_polis ? concat(local.pingap_polis_locations_conf, [local.pingap_polis_conf]) : [],
  ))

  pingap_base_conf = <<-EOT
    # The root filesystem is read-only; /tmp is an emptyDir.
    [basic]
    pid_file = "/tmp/pingap.pid"
    upgrade_sock = "/tmp/pingap_upgrade.sock"
  EOT

  pingap_certificates_conf = [for i, _ in local.proxy_tls_secrets : <<-EOT
    [certificates.ory-${i}]
    tls_cert = "/opt/pingap/certs/${i}/tls.crt"
    tls_key = "/opt/pingap/certs/${i}/tls.key"
    is_default = ${i == 0}
  EOT
  ]

  # Each location strips its prefix (rewrite) so the upstream sees root paths.
  # Hydra/Kratos emit prefixed absolute URLs (issuer/base_url carry the path),
  # so the browser round-trips through the same prefix.
  pingap_hydra_kratos_conf = <<-EOT
    [upstreams.hydra]
    addrs = ["hydra-public.${var.namespace}.svc.cluster.local:4444"]
    discovery = "dns"

    [upstreams.kratos]
    addrs = ["kratos-public.${var.namespace}.svc.cluster.local:4433"]
    discovery = "dns"

    [locations.hydra]
    path = "/hydra"
    upstream = "hydra"
    rewrite = "^/hydra/?(.*) /$1"
    proxy_set_headers = ["X-Forwarded-Proto:https"]

    [locations.kratos]
    path = "/kratos"
    upstream = "kratos"
    rewrite = "^/kratos/?(.*) /$1"
    proxy_set_headers = ["X-Forwarded-Proto:https"]

    # Serve Hydra's metadata at the RFC8414 path-inserted URLs that OAuth/MCP
    # clients probe for a path-based issuer; Hydra only serves them path-appended
    # under /hydra. Issuer stays .../hydra, so issuer-match passes.
    [locations.hydra-oauth-metadata]
    path = "/.well-known/oauth-authorization-server/hydra"
    upstream = "hydra"
    rewrite = "^/.well-known/oauth-authorization-server/hydra /.well-known/oauth-authorization-server"
    proxy_set_headers = ["X-Forwarded-Proto:https"]

    [locations.hydra-oidc-metadata]
    path = "/.well-known/openid-configuration/hydra"
    upstream = "hydra"
    rewrite = "^/.well-known/openid-configuration/hydra /.well-known/openid-configuration"
    proxy_set_headers = ["X-Forwarded-Proto:https"]

    [servers.ory]
    addr = "0.0.0.0:8443"
    global_certificates = true
    locations = ["hydra", "kratos", "hydra-oauth-metadata", "hydra-oidc-metadata"]
  EOT

  pingap_polis_locations_conf = [for i, path in local.polis_sign_in_paths : <<-EOT
    [locations.polis-${i}]
    path = "${path}"
    upstream = "polis"
    proxy_set_headers = ["X-Forwarded-Proto:https"]
  EOT
  ]

  pingap_polis_conf = <<-EOT
    [upstreams.polis]
    addrs = ["polis.${var.namespace}.svc.cluster.local:5225"]
    discovery = "dns"

    [servers.polis]
    addr = "0.0.0.0:${local.polis_proxy_port}"
    global_certificates = true
    locations = ${jsonencode([for i, _ in local.polis_sign_in_paths : "polis-${i}"])}
  EOT
}

resource "kubernetes_config_map_v1" "single_domain_proxy" {
  count = local.proxy_enabled ? 1 : 0

  metadata {
    name      = local.single_domain_proxy_name
    namespace = var.namespace
  }

  data = {
    "pingap.toml" = local.single_domain_pingap_conf
  }

  depends_on = [kubernetes_namespace.ory]
}

resource "kubernetes_deployment_v1" "single_domain_proxy" {
  count = local.proxy_enabled ? 1 : 0

  metadata {
    name      = local.single_domain_proxy_name
    namespace = var.namespace
    labels    = { "app.kubernetes.io/name" = local.single_domain_proxy_name }
  }

  spec {
    replicas = 2

    selector {
      match_labels = { "app.kubernetes.io/name" = local.single_domain_proxy_name }
    }

    template {
      metadata {
        labels = { "app.kubernetes.io/name" = local.single_domain_proxy_name }
        # Roll the pods when the config changes.
        annotations = { "checksum/config" = sha256(local.single_domain_pingap_conf) }
      }

      spec {
        node_selector                   = var.node_selector
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = 65532
          run_as_group    = 65532
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        # Same OEL registry pull secret as the Ory pods, so a hardened image
        # published under the OEL proxy authenticates with the license key. The
        # default public image ignores it.
        image_pull_secrets {
          name = kubernetes_secret.ory_oel_registry.metadata[0].name
        }

        container {
          name = "pingap"
          # Defaults to the public pingap image, pinned by digest. Override with
          # a hardened build (e.g. the cloud team's distroless pingap) pulled
          # through the OEL registry proxy; see single_domain_proxy_image.
          image             = var.single_domain_proxy_image
          image_pull_policy = "IfNotPresent"
          # autoreload is what picks up a renewed certificate.
          args = ["-c", "/opt/pingap/conf", "--autoreload"]

          dynamic "port" {
            for_each = local.proxy_ports
            content {
              name           = port.key
              container_port = port.value
              protocol       = "TCP"
            }
          }

          # subPath so the dir holds only pingap.toml. A plain ConfigMap dir mount
          # also exposes the ..data/..timestamp symlink copies, which pingap reads
          # as duplicate config and fails to parse.
          volume_mount {
            name       = "config"
            mount_path = "/opt/pingap/conf/pingap.toml"
            sub_path   = "pingap.toml"
            read_only  = true
          }

          dynamic "volume_mount" {
            for_each = local.proxy_tls_secrets
            content {
              name       = "tls-${volume_mount.key}"
              mount_path = "/opt/pingap/certs/${volume_mount.key}"
              read_only  = true
            }
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          liveness_probe {
            tcp_socket { port = values(local.proxy_ports)[0] }
            initial_delay_seconds = 5
            period_seconds        = 10
          }

          readiness_probe {
            tcp_socket { port = values(local.proxy_ports)[0] }
            initial_delay_seconds = 3
            period_seconds        = 5
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "64Mi"
            }
            limits = {
              memory = "256Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            capabilities {
              drop = ["ALL"]
            }
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.single_domain_proxy[0].metadata[0].name
          }
        }

        dynamic "volume" {
          for_each = local.proxy_tls_secrets
          content {
            name = "tls-${volume.key}"
            secret {
              secret_name = volume.value
            }
          }
        }

        volume {
          name = "tmp"
          empty_dir {
            size_limit = "16Mi"
          }
        }
      }
    }
  }

  depends_on = [
    module.ory_kratos,
    module.ory_hydra,
    module.ory_polis,
    kubectl_manifest.ory_certificate,
    kubernetes_secret.ory_oel_registry,
  ]
}

resource "kubernetes_service_v1" "single_domain_proxy_lb" {
  count = local.single_domain_enabled ? 1 : 0

  metadata {
    name        = "${local.single_domain_proxy_name}-lb"
    namespace   = var.namespace
    annotations = merge(var.lb_annotations, try(var.lb_overrides["single_domain"].annotations, {}))
  }

  spec {
    type                        = var.service_type
    load_balancer_class         = local.load_balancer ? var.lb_load_balancer_class : null
    external_traffic_policy     = local.load_balancer ? var.lb_external_traffic_policy : null
    load_balancer_source_ranges = local.load_balancer ? try(var.lb_overrides["single_domain"].source_ranges, null) : null
    load_balancer_ip            = local.load_balancer ? try(var.lb_overrides["single_domain"].load_balancer_ip, null) : null

    selector = { "app.kubernetes.io/name" = local.single_domain_proxy_name }

    port {
      name        = "https"
      port        = 443
      target_port = 8443
      protocol    = "TCP"
    }
  }

  wait_for_load_balancer = local.load_balancer

  lifecycle {
    ignore_changes = [
      metadata[0].annotations["networking.gke.io/target-pool"],
      metadata[0].annotations["cloud.google.com/neg"],
    ]
  }

  depends_on = [kubernetes_deployment_v1.single_domain_proxy]
}

# Metrics proxy (when enable_service_monitors) --------------------------------
#
# Ory serves its prometheus metrics only on the admin listener, beside the
# unauthenticated admin API (Hydra's includes its private signing keys). The
# scraper reaches this nginx instead, which forwards GET /admin/metrics/prometheus
# to one Kratos or Hydra pod (or /metrics/prometheus to the Kratos courier) and
# refuses everything else.

locals {
  metrics_proxy_name       = "ory-metrics-proxy"
  metrics_proxy_port       = 8080
  metrics_proxy_pod_labels = { "app.kubernetes.io/name" = local.metrics_proxy_name }

  # The chart ServiceMonitors keep one target per Kratos/Hydra pod, so every
  # replica is scraped. These relabelings keep the pod as the instance label
  # but send the scrape to the proxy, naming the pod's app and IP in the path.
  # The Kratos chart applies them to the courier's ServiceMonitor too, which
  # is why the app comes from the pod label (kratos or kratos-courier).
  metrics_proxy_relabelings = {
    for app in ["kratos", "hydra"] : app => var.enable_service_monitors ? [
      { sourceLabels = ["__address__"], separator = ";", regex = "(.*)", targetLabel = "instance", replacement = "$1" },
      { sourceLabels = ["__meta_kubernetes_pod_label_app_kubernetes_io_name", "__meta_kubernetes_pod_ip"], separator = ";", regex = "(.+);(.+)", targetLabel = "__metrics_path__", replacement = "/$1/$2/metrics" },
      { sourceLabels = ["__address__"], separator = ";", regex = "(.*)", targetLabel = "__address__", replacement = "${local.metrics_proxy_name}.${var.namespace}.svc.cluster.local:${local.metrics_proxy_port}" },
    ] : []
  }

  # Only IPv4 pod addresses match, and only the metrics paths are ever
  # requested upstream. Temp files and the pid go to the /tmp emptyDir.
  metrics_proxy_nginx_conf = <<-EOT
    worker_processes 1;
    pid /tmp/nginx.pid;
    error_log /dev/stderr warn;

    events {
      worker_connections 64;
    }

    http {
      access_log off;
      server_tokens off;
      client_max_body_size 1k;
      client_body_temp_path /tmp/client_temp;
      proxy_temp_path /tmp/proxy_temp;
      fastcgi_temp_path /tmp/fastcgi_temp;
      uwsgi_temp_path /tmp/uwsgi_temp;
      scgi_temp_path /tmp/scgi_temp;

      proxy_connect_timeout 5s;
      proxy_read_timeout 25s;

      server {
        listen ${local.metrics_proxy_port};

        location ~ "^/kratos/(?<pod_ip>[0-9]{1,3}(\.[0-9]{1,3}){3})/metrics$" {
          limit_except GET { deny all; }
          proxy_pass http://$pod_ip:4434/admin/metrics/prometheus;
        }

        location ~ "^/kratos-courier/(?<pod_ip>[0-9]{1,3}(\.[0-9]{1,3}){3})/metrics$" {
          limit_except GET { deny all; }
          proxy_pass http://$pod_ip:4434/metrics/prometheus;
        }

        location ~ "^/hydra/(?<pod_ip>[0-9]{1,3}(\.[0-9]{1,3}){3})/metrics$" {
          limit_except GET { deny all; }
          proxy_pass http://$pod_ip:4445/admin/metrics/prometheus;
        }

        location / {
          return 404;
        }
      }
    }
  EOT
}

resource "kubernetes_config_map_v1" "metrics_proxy" {
  count = var.enable_service_monitors ? 1 : 0

  metadata {
    name      = local.metrics_proxy_name
    namespace = var.namespace
  }

  data = {
    "nginx.conf" = local.metrics_proxy_nginx_conf
  }

  depends_on = [kubernetes_namespace.ory]
}

resource "kubernetes_deployment_v1" "metrics_proxy" {
  count = var.enable_service_monitors ? 1 : 0

  metadata {
    name      = local.metrics_proxy_name
    namespace = var.namespace
    labels    = local.metrics_proxy_pod_labels
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.metrics_proxy_pod_labels
    }

    template {
      metadata {
        labels      = local.metrics_proxy_pod_labels
        annotations = { "checksum/config" = sha256(local.metrics_proxy_nginx_conf) }
      }

      spec {
        node_selector                   = var.node_selector
        automount_service_account_token = false
        enable_service_links            = false

        security_context {
          run_as_non_root = true
          run_as_user     = 101
          run_as_group    = 101
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name  = "nginx"
          image = var.metrics_proxy_image
          # Skips the image's entrypoint scripts, which rewrite files under /etc.
          command = ["nginx", "-g", "daemon off;"]

          port {
            name           = "http"
            container_port = local.metrics_proxy_port
            protocol       = "TCP"
          }

          volume_mount {
            name       = "config"
            mount_path = "/etc/nginx/nginx.conf"
            sub_path   = "nginx.conf"
            read_only  = true
          }

          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }

          liveness_probe {
            tcp_socket { port = local.metrics_proxy_port }
            period_seconds = 10
          }

          readiness_probe {
            tcp_socket { port = local.metrics_proxy_port }
            period_seconds = 5
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "16Mi"
            }
            limits = {
              cpu    = "100m"
              memory = "64Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true
            capabilities {
              drop = ["ALL"]
            }
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.metrics_proxy[0].metadata[0].name
          }
        }

        volume {
          name = "tmp"
          empty_dir {
            size_limit = "16Mi"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "metrics_proxy" {
  count = var.enable_service_monitors ? 1 : 0

  metadata {
    name      = local.metrics_proxy_name
    namespace = var.namespace
    labels    = local.metrics_proxy_pod_labels
  }

  spec {
    type     = "ClusterIP"
    selector = local.metrics_proxy_pod_labels

    port {
      name        = "http"
      port        = local.metrics_proxy_port
      target_port = local.metrics_proxy_port
      protocol    = "TCP"
    }
  }

  depends_on = [kubernetes_namespace.ory]
}

# The scraper reaches the proxy and nothing else in this namespace. It admits
# the scraper's pods and nothing else in the monitoring namespace.
resource "kubernetes_network_policy_v1" "metrics_proxy_ingress" {
  count = var.enable_service_monitors ? 1 : 0

  metadata {
    name      = "allow-${local.metrics_proxy_name}-ingress"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = local.metrics_proxy_pod_labels
    }
    policy_types = ["Ingress"]

    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = var.monitoring_namespace
          }
        }
        pod_selector {
          match_labels = var.metrics_scraper_pod_labels
        }
      }

      ports {
        protocol = "TCP"
        port     = local.metrics_proxy_port
      }
    }
  }

  depends_on = [kubernetes_namespace.ory]
}

# The proxy takes its upstream address from the request path, so pin where it
# can connect: the Kratos and Hydra admin ports and the courier's metrics port,
# nowhere else.
resource "kubernetes_network_policy_v1" "metrics_proxy_egress" {
  count = var.enable_service_monitors ? 1 : 0

  metadata {
    name      = "allow-${local.metrics_proxy_name}-egress"
    namespace = var.namespace
  }

  spec {
    pod_selector {
      match_labels = local.metrics_proxy_pod_labels
    }
    policy_types = ["Egress"]

    egress {
      to {
        pod_selector {
          match_labels = local.kratos_pod_labels
        }
      }
      ports {
        protocol = "TCP"
        port     = 4434
      }
    }

    egress {
      to {
        pod_selector {
          match_labels = local.kratos_courier_pod_labels
        }
      }
      ports {
        protocol = "TCP"
        port     = 4434
      }
    }

    egress {
      to {
        pod_selector {
          match_labels = local.hydra_pod_labels
        }
      }
      ports {
        protocol = "TCP"
        port     = 4445
      }
    }
  }

  depends_on = [kubernetes_namespace.ory]
}
