mock_provider "aws" {}

mock_provider "stripe" {}

variables {
  product                              = "flag"
  environment                          = "staging"
  stripe_account_id                    = "acct_1UkxmoI383NKypyv"
  stripe_webhook_url                   = "https://api.staging.example.com/billing/stripe/webhook"
  stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"

  products = {
    pro = {
      name               = "Flagvane Pro"
      tax_code           = "txcd_10103001"
      marketing_features = ["Unlimited flags", "Experiments"]
    }
  }

  meters = {
    evaluations = {
      display_name = "Flag evaluations"
      event_name   = "flag_evaluations"
    }
  }

  prices = {
    pro_monthly = {
      product      = "pro"
      unit_amount  = 1500
      lookup_key   = "pro_monthly"
      tax_behavior = "exclusive"
      recurring = {
        interval = "month"
      }
    }
    seats = {
      product    = "pro"
      tiers_mode = "graduated"
      tiers = [
        { up_to = "5", unit_amount = 0 },
        { up_to = "50", unit_amount = 800 },
        { up_to = "inf", unit_amount = 500, flat_amount = 1000 },
      ]
      recurring = {
        interval = "month"
      }
    }
    evaluations = {
      product             = "pro"
      unit_amount_decimal = "0.05"
      lookup_key          = "evaluations"
      recurring = {
        interval = "month"
        meter    = "evaluations"
      }
      transform_quantity = {
        divide_by = 1000
        round     = "up"
      }
    }
    setup = {
      product     = "pro"
      unit_amount = 9900
    }
  }
}

run "a_flat_recurring_price_is_per_unit_and_licensed" {
  command = plan

  assert {
    condition     = stripe_price.this["pro_monthly"].billing_scheme == "per_unit" && stripe_price.this["pro_monthly"].unit_amount == 1500
    error_message = "A unit_amount price must be per_unit at that amount."
  }

  assert {
    condition     = stripe_price.this["pro_monthly"].recurring[0].usage_type == "licensed" && stripe_price.this["pro_monthly"].recurring[0].interval == "month"
    error_message = "A price without a meter must be a licensed monthly price."
  }

  assert {
    condition     = stripe_price.this["pro_monthly"].lookup_key == "pro_monthly" && stripe_price.this["pro_monthly"].currency == "usd"
    error_message = "The lookup key must pass through, and the currency must default to usd."
  }

  assert {
    condition     = stripe_price.this["pro_monthly"].metadata["module_key"] == "pro_monthly" && stripe_price.this["pro_monthly"].metadata["managed_by"] == "terraform"
    error_message = "Every price must carry its module key and managed_by metadata."
  }
}

run "a_one_time_price_has_no_recurring_block" {
  command = plan

  assert {
    condition     = length(stripe_price.this["setup"].recurring) == 0
    error_message = "A price without recurring must be one-time."
  }
}

run "a_graduated_price_is_tiered_and_ends_at_inf" {
  command = plan

  assert {
    condition     = stripe_price.this["seats"].billing_scheme == "tiered" && stripe_price.this["seats"].tiers_mode == "graduated"
    error_message = "A tiered price must be billing_scheme tiered in the given tiers_mode."
  }

  assert {
    condition     = [for tier in stripe_price.this["seats"].tiers : tier.up_to] == ["5", "50", "inf"]
    error_message = "Tiers must keep their order and their up_to bounds."
  }

  assert {
    condition     = stripe_price.this["seats"].tiers[2].flat_amount == 1000 && stripe_price.this["seats"].tiers[0].unit_amount == 0
    error_message = "A tier's flat_amount must pass through, and a free first tier must stay 0."
  }
}

run "a_metered_price_bills_its_meter_with_a_transform" {
  command = apply

  assert {
    condition     = stripe_price.this["evaluations"].recurring[0].usage_type == "metered"
    error_message = "A price with a meter must be metered."
  }

  assert {
    condition     = stripe_price.this["evaluations"].recurring[0].meter == stripe_billing_meter.this["evaluations"].id
    error_message = "A metered price must point at its meter's id."
  }

  assert {
    condition     = stripe_price.this["evaluations"].transform_quantity.divide_by == 1000 && stripe_price.this["evaluations"].transform_quantity.round == "up"
    error_message = "transform_quantity must pass through."
  }

  assert {
    condition     = stripe_price.this["evaluations"].product == stripe_product.this["pro"].id
    error_message = "A price must attach to its product's id."
  }

  assert {
    condition     = output.price_lookup_keys == { pro_monthly = "pro_monthly", evaluations = "evaluations" }
    error_message = "price_lookup_keys must list only the prices with a lookup key."
  }
}

run "the_product_carries_its_tax_code_and_features" {
  command = plan

  assert {
    condition     = stripe_product.this["pro"].tax_code == "txcd_10103001" && stripe_product.this["pro"].type == "service"
    error_message = "The product must be a service with its tax code."
  }

  assert {
    condition     = [for feature in stripe_product.this["pro"].marketing_features : feature.name] == ["Unlimited flags", "Experiments"]
    error_message = "Marketing features must pass through in order."
  }
}

run "a_price_with_two_amounts_is_refused" {
  command = plan

  variables {
    prices = {
      bad = {
        product     = "pro"
        unit_amount = 100
        tiers_mode  = "volume"
        tiers       = [{ up_to = "inf", unit_amount = 100 }]
      }
    }
  }

  expect_failures = [var.prices]
}

run "tiers_that_do_not_end_at_inf_are_refused" {
  command = plan

  variables {
    prices = {
      bad = {
        product    = "pro"
        tiers_mode = "graduated"
        tiers      = [{ up_to = "10", unit_amount = 100 }, { up_to = "20", unit_amount = 50 }]
      }
    }
  }

  expect_failures = [var.prices]
}

run "descending_tiers_are_refused" {
  command = plan

  variables {
    prices = {
      bad = {
        product    = "pro"
        tiers_mode = "graduated"
        tiers      = [{ up_to = "20", unit_amount = 100 }, { up_to = "10", unit_amount = 50 }, { up_to = "inf", unit_amount = 10 }]
      }
    }
  }

  expect_failures = [var.prices]
}

run "a_price_for_an_unknown_product_is_refused" {
  command = plan

  variables {
    prices = {
      bad = {
        product     = "missing"
        unit_amount = 100
      }
    }
  }

  expect_failures = [var.prices]
}

run "a_price_on_an_unknown_meter_is_refused" {
  command = plan

  variables {
    prices = {
      bad = {
        product     = "pro"
        unit_amount = 1
        recurring   = { interval = "month", meter = "missing" }
      }
    }
  }

  expect_failures = [var.prices]
}

run "a_shared_lookup_key_is_refused" {
  command = plan

  variables {
    prices = {
      one = { product = "pro", unit_amount = 100, lookup_key = "same" }
      two = { product = "pro", unit_amount = 200, lookup_key = "same" }
    }
  }

  expect_failures = [var.prices]
}

run "a_fractional_unit_amount_is_refused" {
  command = plan

  variables {
    prices = {
      bad = { product = "pro", unit_amount = 15.5 }
    }
  }

  expect_failures = [var.prices]
}
