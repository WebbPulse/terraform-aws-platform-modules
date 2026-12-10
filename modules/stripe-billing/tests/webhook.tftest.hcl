mock_provider "aws" {}

mock_provider "stripe" {}

variables {
  product                              = "flag"
  environment                          = "staging"
  stripe_account_id                    = "acct_1UkxmoI383NKypyv"
  stripe_webhook_url                   = "https://api.staging.example.com/billing/stripe/webhook"
  stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"
}

run "the_endpoint_posts_to_the_tenant_foundation_url_with_the_handled_events" {
  command = plan

  assert {
    condition     = stripe_webhook_endpoint.this.url == "https://api.staging.example.com/billing/stripe/webhook"
    error_message = "The endpoint must post to stripe_webhook_url."
  }

  assert {
    condition     = contains(stripe_webhook_endpoint.this.enabled_events, "customer.subscription.updated") && contains(stripe_webhook_endpoint.this.enabled_events, "checkout.session.completed") && !contains(stripe_webhook_endpoint.this.enabled_events, "*")
    error_message = "The default events must be the ones webbpulse.integrations.stripe handles, never the wildcard."
  }

  assert {
    condition     = stripe_webhook_endpoint.this.description == "flag-staging billing webhook, managed by Terraform"
    error_message = "The endpoint description must name the product and environment."
  }
}

run "the_signing_secret_overwrites_the_tenant_foundation_parameter" {
  command = apply

  assert {
    condition     = aws_ssm_parameter.webhook_secret[0].name == "/flag/staging/stripe/webhook-signing-secret" && aws_ssm_parameter.webhook_secret[0].overwrite
    error_message = "The secret must overwrite the parameter tenant-foundation created, not a new one."
  }

  assert {
    condition     = aws_ssm_parameter.webhook_secret[0].type == "SecureString" && aws_ssm_parameter.webhook_secret[0].tier == "Standard" && aws_ssm_parameter.webhook_secret[0].key_id == "alias/aws/ssm"
    error_message = "The parameter must stay a standard-tier SecureString under aws/ssm, matching tenant-foundation so neither module drifts the other."
  }

  assert {
    condition     = aws_ssm_parameter.webhook_secret[0].value_wo == null
    error_message = "The secret must be written write-only, so it never lands in the parameter's state."
  }

  assert {
    condition     = aws_ssm_parameter.webhook_secret[0].value_wo_version == parseint(substr(sha256(stripe_webhook_endpoint.this.id), 0, 12), 16)
    error_message = "The write version must follow the endpoint id, so a replaced endpoint rewrites the secret."
  }

  assert {
    condition     = output.webhook_endpoint_id == stripe_webhook_endpoint.this.id && output.webhook_secret_parameter_name == "/flag/staging/stripe/webhook-signing-secret"
    error_message = "The endpoint id and parameter name must be outputs."
  }
}

run "an_adopted_endpoint_can_skip_the_secret_write" {
  command = plan

  variables {
    write_webhook_secret = false
  }

  assert {
    condition     = length(aws_ssm_parameter.webhook_secret) == 0 && output.webhook_secret_parameter_name == null
    error_message = "write_webhook_secret = false must write nothing to SSM."
  }
}

run "a_live_key_in_staging_fails_the_postcondition" {
  command   = apply
  state_key = "live_key_in_staging"

  override_resource {
    target = stripe_webhook_endpoint.this
    values = {
      livemode = true
    }
  }

  expect_failures = [stripe_webhook_endpoint.this]
}

run "a_live_key_in_production_passes" {
  command   = apply
  state_key = "live_key_in_production"

  variables {
    environment = "prod"
    live_mode   = true
  }

  override_resource {
    target = stripe_webhook_endpoint.this
    values = {
      livemode = true
    }
  }

  assert {
    condition     = stripe_webhook_endpoint.this.livemode
    error_message = "A live key must be accepted when live_mode is true."
  }
}

run "the_wildcard_event_is_refused" {
  command = plan

  variables {
    webhook_events = ["*"]
  }

  expect_failures = [var.webhook_events]
}

run "a_plain_http_url_is_refused" {
  command = plan

  variables {
    stripe_webhook_url = "http://api.staging.example.com/billing/stripe/webhook"
  }

  expect_failures = [var.stripe_webhook_url]
}

run "a_malformed_account_id_is_refused" {
  command = plan

  variables {
    stripe_account_id = "1UkxmoI383NKypyv"
  }

  expect_failures = [var.stripe_account_id]
}
