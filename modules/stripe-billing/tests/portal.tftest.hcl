mock_provider "aws" {}

mock_provider "stripe" {}

variables {
  product                              = "flag"
  environment                          = "staging"
  stripe_account_id                    = "acct_1UkxmoI383NKypyv"
  stripe_webhook_url                   = "https://api.staging.example.com/billing/stripe/webhook"
  stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"

  products = {
    pro  = { name = "Pro" }
    team = { name = "Team" }
  }

  prices = {
    pro_monthly  = { product = "pro", unit_amount = 1500, recurring = { interval = "month" } }
    pro_yearly   = { product = "pro", unit_amount = 15000, recurring = { interval = "year" } }
    pro_retired  = { product = "pro", unit_amount = 1200, active = false, recurring = { interval = "month" } }
    pro_setup    = { product = "pro", unit_amount = 9900 }
    team_monthly = { product = "team", unit_amount = 4000, recurring = { interval = "month" } }
  }

  tax_rates = {
    vat = {
      display_name = "VAT"
      percentage   = 20
      inclusive    = false
      country      = "GB"
      tax_type     = "vat"
    }
  }
}

run "no_portal_is_managed_by_default" {
  command = plan

  assert {
    condition     = length(stripe_billing_portal_configuration.this) == 0 && output.portal_configuration_id == null
    error_message = "portal = null must manage no portal configuration."
  }
}

run "the_portal_defaults_cancel_at_period_end_without_plan_switching" {
  command = plan

  variables {
    portal = {
      headline           = "Flagvane billing"
      privacy_policy_url = "https://flagvane.com/privacy"
    }
  }

  assert {
    condition     = stripe_billing_portal_configuration.this[0].features.subscription_cancel.mode == "at_period_end" && stripe_billing_portal_configuration.this[0].features.subscription_cancel.enabled
    error_message = "Cancellation must default on, at period end."
  }

  assert {
    condition     = !stripe_billing_portal_configuration.this[0].features.subscription_update.enabled
    error_message = "Plan switching must default off."
  }

  assert {
    condition     = stripe_billing_portal_configuration.this[0].features.customer_update.allowed_updates == tolist(["email", "address", "tax_id"])
    error_message = "Customers must be able to edit email, address and tax id by default."
  }

  assert {
    condition     = stripe_billing_portal_configuration.this[0].business_profile.headline == "Flagvane billing" && stripe_billing_portal_configuration.this[0].name == "flag-staging customer portal"
    error_message = "The business profile and name must pass through."
  }
}

run "plan_switching_offers_each_products_active_recurring_prices" {
  command = apply

  variables {
    portal = {
      plan_switching = {
        enabled  = true
        products = ["pro", "team"]
      }
    }
  }

  assert {
    condition = [for entry in stripe_billing_portal_configuration.this[0].features.subscription_update.products : { product = entry.product, prices = entry.prices }] == [
      { product = stripe_product.this["pro"].id, prices = tolist([stripe_price.this["pro_monthly"].id, stripe_price.this["pro_yearly"].id]) },
      { product = stripe_product.this["team"].id, prices = tolist([stripe_price.this["team_monthly"].id]) },
    ]
    error_message = "Plan switching must offer every active recurring price of each listed product, and no archived or one-time price."
  }
}

run "the_tax_rate_passes_through" {
  command = plan

  assert {
    condition     = stripe_tax_rate.this["vat"].percentage == 20 && !stripe_tax_rate.this["vat"].inclusive && stripe_tax_rate.this["vat"].country == "GB"
    error_message = "A tax rate's percentage, inclusive and country must pass through."
  }
}

run "plan_switching_an_unknown_product_is_refused" {
  command = plan

  variables {
    portal = {
      plan_switching = { enabled = true, products = ["missing"] }
    }
  }

  expect_failures = [var.portal]
}

run "an_unknown_cancellation_reason_is_refused" {
  command = plan

  variables {
    portal = {
      cancel = { cancellation_reasons = ["bored"] }
    }
  }

  expect_failures = [var.portal]
}

run "a_tax_rate_over_100_percent_is_refused" {
  command = plan

  variables {
    tax_rates = {
      bad = { display_name = "Bad", percentage = 120, inclusive = false }
    }
  }

  expect_failures = [var.tax_rates]
}
