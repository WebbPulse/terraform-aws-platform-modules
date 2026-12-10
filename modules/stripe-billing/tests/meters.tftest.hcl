mock_provider "aws" {}

mock_provider "stripe" {}

variables {
  product                              = "flag"
  environment                          = "staging"
  stripe_account_id                    = "acct_1UkxmoI383NKypyv"
  stripe_webhook_url                   = "https://api.staging.example.com/billing/stripe/webhook"
  stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"

  meters = {
    evaluations = {
      display_name = "Flag evaluations"
      event_name   = "flag_evaluations"
    }
    seats = {
      display_name         = "Active seats"
      event_name           = "active_seats"
      aggregation          = "last"
      customer_payload_key = "customer"
      value_payload_key    = "seats"
      event_time_window    = "day"
    }
    logins = {
      display_name = "Logins"
      event_name   = "logins"
      aggregation  = "count"
    }
  }
}

run "a_sum_meter_maps_customers_by_id_and_reads_value" {
  command = plan

  assert {
    condition     = stripe_billing_meter.this["evaluations"].default_aggregation[0].formula == "sum"
    error_message = "A meter must default to sum."
  }

  assert {
    condition     = stripe_billing_meter.this["evaluations"].customer_mapping[0].type == "by_id" && stripe_billing_meter.this["evaluations"].customer_mapping[0].event_payload_key == "stripe_customer_id"
    error_message = "Customers must map by id from stripe_customer_id by default."
  }

  assert {
    condition     = stripe_billing_meter.this["evaluations"].value_settings[0].event_payload_key == "value"
    error_message = "A sum meter must read value by default."
  }
}

run "payload_keys_and_the_time_window_pass_through" {
  command = plan

  assert {
    condition     = stripe_billing_meter.this["seats"].default_aggregation[0].formula == "last" && stripe_billing_meter.this["seats"].event_time_window == "day"
    error_message = "aggregation and event_time_window must pass through."
  }

  assert {
    condition     = stripe_billing_meter.this["seats"].customer_mapping[0].event_payload_key == "customer" && stripe_billing_meter.this["seats"].value_settings[0].event_payload_key == "seats"
    error_message = "Custom payload keys must pass through."
  }
}

run "a_count_meter_takes_no_value_settings" {
  command = plan

  assert {
    condition     = length(stripe_billing_meter.this["logins"].value_settings) == 0
    error_message = "A count meter counts events and must not name a value key."
  }

  assert {
    condition     = output.meter_event_names == { evaluations = "flag_evaluations", seats = "active_seats", logins = "logins" }
    error_message = "meter_event_names must map each key to its event name."
  }
}

run "two_meters_on_one_event_name_are_refused" {
  command = plan

  variables {
    meters = {
      one = { display_name = "One", event_name = "same" }
      two = { display_name = "Two", event_name = "same" }
    }
  }

  expect_failures = [var.meters]
}

run "an_unknown_aggregation_is_refused" {
  command = plan

  variables {
    meters = {
      bad = { display_name = "Bad", event_name = "bad", aggregation = "max" }
    }
  }

  expect_failures = [var.meters]
}
