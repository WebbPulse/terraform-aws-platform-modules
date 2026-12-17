mock_provider "stripe" {}

variables {
  product           = "flag"
  environment       = "staging"
  stripe_account_id = "acct_1UkxmoI383NKypyv"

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

run "plan_switching_products_default_to_a_fixed_quantity" {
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
    condition     = alltrue([for entry in stripe_billing_portal_configuration.this[0].features.subscription_update.products : !entry.adjustable_quantity.enabled])
    error_message = "Every plan-switching product must default to a quantity customers cannot adjust."
  }
}

run "the_default_adjustable_quantity_sends_the_minimum_stripe_stores" {
  command = plan

  variables {
    portal = {
      plan_switching = {
        enabled  = true
        products = ["pro", "team"]
      }
    }
  }

  assert {
    condition = [for entry in stripe_billing_portal_configuration.this[0].features.subscription_update.products : { enabled = entry.adjustable_quantity.enabled, minimum = entry.adjustable_quantity.minimum }] == [
      { enabled = false, minimum = 1 },
      { enabled = false, minimum = 1 },
    ]
    error_message = "The default adjustable_quantity must send minimum = 1, the value Stripe stores, so the apply converges."
  }
}

run "an_adjustable_quantity_without_a_minimum_sends_1" {
  command = plan

  variables {
    portal = {
      plan_switching = {
        enabled             = true
        products            = ["pro"]
        adjustable_quantity = { enabled = true, maximum = 50 }
      }
    }
  }

  assert {
    condition     = stripe_billing_portal_configuration.this[0].features.subscription_update.products[0].adjustable_quantity == { enabled = true, minimum = 1, maximum = 50 }
    error_message = "An adjustable_quantity that leaves minimum unset must send minimum = 1."
  }
}

run "adjustable_quantity_passes_through_to_each_product" {
  command = apply

  variables {
    portal = {
      plan_switching = {
        enabled             = true
        products            = ["pro", "team"]
        adjustable_quantity = { enabled = true, minimum = 1, maximum = 50 }
      }
    }
  }

  assert {
    condition = [for entry in stripe_billing_portal_configuration.this[0].features.subscription_update.products : entry.adjustable_quantity] == [
      { enabled = true, minimum = 1, maximum = 50 },
      { enabled = true, minimum = 1, maximum = 50 },
    ]
    error_message = "adjustable_quantity must reach every plan-switching product with its minimum and maximum."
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

run "an_adjustable_quantity_minimum_above_its_maximum_is_refused" {
  command = plan

  variables {
    portal = {
      plan_switching = {
        enabled             = true
        products            = ["pro"]
        adjustable_quantity = { enabled = true, minimum = 10, maximum = 5 }
      }
    }
  }

  expect_failures = [var.portal]
}

run "a_negative_adjustable_quantity_minimum_is_refused" {
  command = plan

  variables {
    portal = {
      plan_switching = {
        enabled             = true
        products            = ["pro"]
        adjustable_quantity = { enabled = true, minimum = -1 }
      }
    }
  }

  expect_failures = [var.portal]
}

run "a_fractional_adjustable_quantity_maximum_is_refused" {
  command = plan

  variables {
    portal = {
      plan_switching = {
        enabled             = true
        products            = ["pro"]
        adjustable_quantity = { enabled = true, maximum = 2.5 }
      }
    }
  }

  expect_failures = [var.portal]
}
