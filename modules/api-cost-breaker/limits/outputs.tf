output "normal" {
  description = "Every limit while open, as the function reads it."
  value       = local.normal
}

output "closed" {
  description = "Every limit while closed, as the function reads it."
  value       = local.closed_limits
}

output "mode" {
  description = "The recorded mode: open, cooling or month."
  value       = local.state.mode
}

output "throttling_rate_limit" {
  description = "The default rate the stage should have right now."
  value       = local.current.default.rate
}

output "throttling_burst_limit" {
  description = "The default burst the stage should have right now."
  value       = local.current.default.burst
}

output "route_settings" {
  description = "The route settings the stage should have right now, in http-api's shape. The keys never change between open and closed."
  value = {
    for key, throttle in local.current.routes : key => {
      throttling_rate_limit    = throttle.rate
      throttling_burst_limit   = throttle.burst
      detailed_metrics_enabled = try(var.route_settings[key].detailed_metrics_enabled, null)
    }
  }
}
