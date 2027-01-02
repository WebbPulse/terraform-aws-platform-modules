terraform {
  required_version = ">= 1.10"
}

locals {
  state = merge(
    { mode = "open", protected = true },
    try({ mode = tostring(jsondecode(var.state_json).mode) }, {}),
    try({ protected = tobool(jsondecode(var.state_json).protected) }, {}),
  )

  closed = contains(["cooling", "month"], local.state.mode)

  route_keys = setunion(keys(var.route_settings), keys(var.protected_routes))

  normal = {
    default = { rate = var.throttling_rate_limit, burst = var.throttling_burst_limit }
    routes = {
      for key in local.route_keys : key => {
        rate  = try(coalesce(var.route_settings[key].throttling_rate_limit), var.throttling_rate_limit)
        burst = try(coalesce(var.route_settings[key].throttling_burst_limit), var.throttling_burst_limit)
      }
    }
  }

  closed_limits = {
    default = { rate = 0, burst = 0 }
    routes = {
      for key in local.route_keys : key => {
        rate  = try(var.protected_routes[key].throttling_rate_limit, 0)
        burst = try(var.protected_routes[key].throttling_burst_limit, 0)
      }
    }
  }

  shut_limits = {
    default = { rate = 0, burst = 0 }
    routes  = { for key in local.route_keys : key => { rate = 0, burst = 0 } }
  }

  current = !local.closed ? local.normal : local.state.protected ? local.closed_limits : local.shut_limits
}
