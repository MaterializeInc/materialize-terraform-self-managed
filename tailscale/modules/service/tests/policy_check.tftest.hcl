# Checks the plan-time tailnet policy check against mocked policies. Run with
# `terraform test` in the module directory; it needs no tailnet credentials.

mock_provider "tailscale" {}

variables {
  service_name     = "materialize"
  tailnet_dns_name = "tail1234.ts.net"
  console_origin   = "https+insecure://10.0.0.10:8080"
  sql_target       = "10.0.0.11:6875"
  issuer           = "https://accounts.google.com"
  subject          = "123"
  routes           = ["10.0.0.10/32", "10.0.0.11/32"]
}

run "complete_policy_passes" {
  command = plan

  override_data {
    target = data.tailscale_acl.current[0]
    values = {
      json = jsonencode({
        tagOwners = { "tag:materialize-connector" = ["autogroup:admin"] }
        autoApprovers = {
          services = { "svc:materialize" = ["tag:materialize-connector"] }
          # A containing CIDR approves both routes.
          routes = { "10.0.0.0/24" = ["tag:materialize-connector"] }
        }
      })
    }
  }
}

run "missing_tag_fails" {
  command = plan

  override_data {
    target = data.tailscale_acl.current[0]
    values = {
      json = jsonencode({
        autoApprovers = {
          services = { "svc:materialize" = ["tag:materialize-connector"] }
          routes   = { "10.0.0.0/24" = ["tag:materialize-connector"] }
        }
      })
    }
  }

  expect_failures = [terraform_data.policy_check]
}

run "unapproved_service_fails" {
  command = plan

  override_data {
    target = data.tailscale_acl.current[0]
    values = {
      json = jsonencode({
        tagOwners = { "tag:materialize-connector" = ["autogroup:admin"] }
        autoApprovers = {
          services = { "svc:other" = ["tag:materialize-connector"] }
          routes   = { "10.0.0.0/24" = ["tag:materialize-connector"] }
        }
      })
    }
  }

  expect_failures = [terraform_data.policy_check]
}

run "route_outside_approved_cidr_fails" {
  command = plan

  override_data {
    target = data.tailscale_acl.current[0]
    values = {
      json = jsonencode({
        tagOwners = { "tag:materialize-connector" = ["autogroup:admin"] }
        autoApprovers = {
          services = { "svc:materialize" = ["tag:materialize-connector"] }
          routes   = { "10.0.0.10/32" = ["tag:materialize-connector"] }
        }
      })
    }
  }

  expect_failures = [terraform_data.policy_check]
}

run "check_can_be_skipped" {
  command = plan

  variables {
    check_tailnet_policy = false
  }
}
