mock_provider "stripe" {}

variables {
  product           = "flag"
  environment       = "staging"
  stripe_account_id = "acct_1UkxmoI383NKypyv"

  products = {
    pro = { name = "Pro" }
  }
}

run "no_webhook_secret_is_planned" {
  command = plan

  assert {
    condition     = output.webhook_endpoint_id == null && output.webhook_secret_parameter_name == null
    error_message = "The deprecated webhook outputs must be null: the module manages no endpoint and writes no secret, so neither can reach Terraform state or a plan."
  }
}

run "a_leftover_webhook_input_is_ignored_with_a_warning" {
  command = plan

  variables {
    stripe_webhook_url                   = "https://api.staging.example.com/billing/stripe/webhook"
    stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"
    write_webhook_secret                 = true
    webhook_events                       = ["*"]
  }

  assert {
    condition     = output.webhook_endpoint_id == null && output.webhook_secret_parameter_name == null
    error_message = "Inputs a caller still passes must be ignored rather than recreate the endpoint or the secret write."
  }

  expect_failures = [check.deprecated_webhook_inputs_are_unset]
}

run "a_live_key_in_staging_fails_the_postcondition" {
  command   = apply
  state_key = "live_key_in_staging"

  override_resource {
    target = stripe_product.this
    values = {
      livemode = true
    }
  }

  expect_failures = [stripe_product.this]
}

run "a_test_key_in_production_fails_the_postcondition" {
  command   = apply
  state_key = "test_key_in_production"

  variables {
    environment = "prod"
    live_mode   = true
    products    = {}
    meters = {
      evaluations = {
        display_name = "Flag evaluations"
        event_name   = "flag_evaluations"
      }
    }
  }

  override_resource {
    target = stripe_billing_meter.this
    values = {
      livemode = false
    }
  }

  expect_failures = [stripe_billing_meter.this]
}

run "a_live_key_in_production_passes" {
  command   = apply
  state_key = "live_key_in_production"

  variables {
    environment = "prod"
    live_mode   = true
  }

  override_resource {
    target = stripe_product.this
    values = {
      livemode = true
    }
  }

  assert {
    condition     = stripe_product.this["pro"].livemode
    error_message = "A live key must be accepted when live_mode is true."
  }
}

run "a_malformed_account_id_is_refused" {
  command = plan

  variables {
    stripe_account_id = "1UkxmoI383NKypyv"
  }

  expect_failures = [var.stripe_account_id]
}
