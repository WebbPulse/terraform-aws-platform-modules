variables {
  throttling_rate_limit  = 150
  throttling_burst_limit = 300
  route_settings = {
    "GET /reports" = { throttling_rate_limit = 5, throttling_burst_limit = 10, detailed_metrics_enabled = true }
  }
  protected_routes = {
    "POST /hooks" = { throttling_rate_limit = 10, throttling_burst_limit = 500 }
  }
}

run "open" {
  module {
    source = "./limits"
  }

  variables {
    state_json = "{\"mode\":\"open\"}"
  }

  assert {
    condition     = output.throttling_rate_limit == 150 && output.route_settings["GET /reports"].throttling_rate_limit == 5
    error_message = "An open API must get its normal limits."
  }
}

run "an_apply_while_cooling_keeps_the_api_closed" {
  module {
    source = "./limits"
  }

  variables {
    state_json = "{\"mode\":\"cooling\",\"protected\":true,\"trips\":[\"2027-01-10T12:00:00+00:00\"],\"until\":\"2027-01-10T12:15:00+00:00\"}"
  }

  assert {
    condition     = output.mode == "cooling" && output.throttling_rate_limit == 0 && output.throttling_burst_limit == 0
    error_message = "A closed API must keep a default of zero."
  }

  assert {
    condition     = output.route_settings["POST /hooks"].throttling_rate_limit == 10 && output.route_settings["POST /hooks"].throttling_burst_limit == 500
    error_message = "A protected route must keep its closed limit."
  }

  assert {
    condition     = output.route_settings["GET /reports"].throttling_rate_limit == 0 && output.route_settings["GET /reports"].detailed_metrics_enabled
    error_message = "Another route must drop to zero and keep its metrics setting."
  }

  assert {
    condition     = keys(output.route_settings) == keys(run.open.route_settings)
    error_message = "The route keys must not change when the API closes, or an apply would delete settings."
  }
}

run "a_monthly_closure_is_closed_too" {
  module {
    source = "./limits"
  }

  variables {
    state_json = "{\"mode\":\"month\",\"protected\":false,\"until\":null}"
  }

  assert {
    condition     = output.throttling_rate_limit == 0 && alltrue([for route in output.route_settings : route.throttling_rate_limit == 0])
    error_message = "Once the protected minutes are spent every route must be at zero."
  }
}

run "an_unreadable_state_counts_as_open" {
  module {
    source = "./limits"
  }

  variables {
    state_json = "not json"
  }

  assert {
    condition     = output.mode == "open" && output.throttling_rate_limit == 150
    error_message = "A damaged record must not close the API through Terraform."
  }
}
