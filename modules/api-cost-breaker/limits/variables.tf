variable "state_json" {
  description = "The breaker's state parameter as it reads now. Anything unreadable counts as open."
  type        = string
}

variable "throttling_rate_limit" {
  description = "Default requests per second while open."
  type        = number
}

variable "throttling_burst_limit" {
  description = "Default burst while open."
  type        = number
}

variable "route_settings" {
  description = "Per-route settings while open, in http-api's shape."
  type = map(object({
    throttling_burst_limit   = optional(number)
    throttling_rate_limit    = optional(number)
    detailed_metrics_enabled = optional(bool)
  }))
}

variable "protected_routes" {
  description = "Routes that keep a limit while closed."
  type = map(object({
    throttling_burst_limit = number
    throttling_rate_limit  = number
  }))
}
