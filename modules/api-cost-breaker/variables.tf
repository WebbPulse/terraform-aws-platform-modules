variable "name" {
  description = "Prefix for every resource, for example standupless-production. Use a distinct name for each API in an account."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]{1,46}$", var.name))
    error_message = "name must be 1 to 46 letters, digits or dashes."
  }
}

variable "api_id" {
  description = "Id of the API to guard, http-api's api_id output or a WebSocket API's id."
  type        = string
}

variable "stage_name" {
  description = "The stage whose throttles the breaker owns."
  type        = string
  default     = "$default"

  validation {
    condition     = can(regex("^(\\$default|[A-Za-z0-9_-]{1,128})$", var.stage_name))
    error_message = "stage_name must be $default, or letters, digits, dashes and underscores."
  }
}

variable "protocol_type" {
  description = "HTTP counts the Count metric. WEBSOCKET counts ConnectCount plus MessageCount, which includes messages the API sends."
  type        = string
  default     = "HTTP"

  validation {
    condition     = contains(["HTTP", "WEBSOCKET"], var.protocol_type)
    error_message = "protocol_type must be HTTP or WEBSOCKET."
  }
}

variable "alarm_topic_arn" {
  description = "Existing SNS topic for alerts, api-alarms' sns_topic_arn output. A topic encrypted with a customer managed key is not supported."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:sns:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]+$", var.alarm_topic_arn))
    error_message = "alarm_topic_arn must be a standard SNS topic ARN."
  }
}

variable "throttling_rate_limit" {
  description = "Default requests per second while open. Set it here and pass the output of the same name to the stage."
  type        = number

  validation {
    condition     = var.throttling_rate_limit > 0
    error_message = "throttling_rate_limit must be above zero."
  }
}

variable "throttling_burst_limit" {
  description = "Default burst while open. Set it here and pass the output of the same name to the stage."
  type        = number

  validation {
    condition     = var.throttling_burst_limit > 0 && floor(var.throttling_burst_limit) == var.throttling_burst_limit
    error_message = "throttling_burst_limit must be a whole number above zero."
  }
}

variable "route_settings" {
  description = "Per-route settings while open, in http-api's shape. An omitted throttle inherits the default. Set them here and pass the output of the same name to the stage."
  type = map(object({
    throttling_burst_limit   = optional(number)
    throttling_rate_limit    = optional(number)
    detailed_metrics_enabled = optional(bool)
  }))
  default = {}
}

variable "protected_routes" {
  description = "Routes that keep working while the API is closed, keyed by route key, each with its own limit for that time. Every other route gets zero."
  type = map(object({
    throttling_burst_limit = number
    throttling_rate_limit  = number
  }))
  default = {}

  validation {
    condition = alltrue([
      for route in values(var.protected_routes) :
      route.throttling_rate_limit > 0 && route.throttling_burst_limit > 0 && floor(route.throttling_burst_limit) == route.throttling_burst_limit
    ])
    error_message = "Each protected route needs a rate above zero and a whole burst above zero."
  }
}

variable "protected_minutes_per_month" {
  description = "Closed minutes in a calendar month that protected routes stay open for. After that they close too, which bounds what a long flood aimed at one of them can cost."
  type        = number
  default     = 1440

  validation {
    condition     = var.protected_minutes_per_month >= 0 && floor(var.protected_minutes_per_month) == var.protected_minutes_per_month
    error_message = "protected_minutes_per_month must be a whole number, zero or more."
  }
}

variable "trip_points" {
  description = "Request counts that close the API: more than requests within period_seconds. Set each well above the busiest real traffic."
  type = map(object({
    requests       = number
    period_seconds = number
  }))
  default = {
    fast      = { requests = 15000, period_seconds = 60 }
    sustained = { requests = 25000, period_seconds = 300 }
  }

  validation {
    condition     = length(var.trip_points) > 0 && length(var.trip_points) <= 10 && alltrue([for key in keys(var.trip_points) : can(regex("^[a-z0-9-]{1,20}$", key))])
    error_message = "trip_points needs 1 to 10 entries, named with lowercase letters, digits or dashes."
  }

  validation {
    condition     = alltrue([for point in values(var.trip_points) : point.requests > 0 && contains([60, 120, 300, 600, 900, 1800, 3600], point.period_seconds)])
    error_message = "Each trip point needs requests above zero and a period_seconds of 60, 120, 300, 600, 900, 1800 or 3600."
  }
}

variable "cooldown_minutes" {
  description = "Minutes to stay closed after the first, second and later trips within 24 hours. Trips past the end of the list wait as long as its last entry, and alert that someone should look."
  type        = list(number)
  default     = [15, 60, 240]

  validation {
    condition     = length(var.cooldown_minutes) > 0 && length(var.cooldown_minutes) <= 20 && alltrue([for minutes in var.cooldown_minutes : minutes >= 5 && floor(minutes) == minutes])
    error_message = "cooldown_minutes needs 1 to 20 entries, each a whole number of 5 or more."
  }
}

variable "reopen_generation" {
  description = "Raise it by one to reopen a closed API early, once. The function acts on a number above the last one it saw, within about two minutes of the apply. Raising it while the API is open changes nothing, and lowering it never does. After a monthly closure it also allows one more full monthly_request_limit, unless that limit was raised above the month's count."
  type        = number
  default     = 0

  validation {
    condition     = var.reopen_generation >= 0 && floor(var.reopen_generation) == var.reopen_generation
    error_message = "reopen_generation must be a whole number of 0 or more."
  }
}

variable "monthly_request_limit" {
  description = "Requests the API lets through in a calendar month (UTC) before it closes until the next one. This is what bounds a flood too slow for a trip point. Alerts go out at warning_percentages of it. It has no default, because the limits of every API in an organization add up to one bill."
  type        = number

  validation {
    condition     = var.monthly_request_limit > 0 && floor(var.monthly_request_limit) == var.monthly_request_limit
    error_message = "monthly_request_limit must be a whole number above zero."
  }
}

variable "warning_percentages" {
  description = "Percentages of monthly_request_limit that send an alert, once each a month. Add an earlier one for an API whose closure would block other work."
  type        = list(number)
  default     = [50, 80]

  validation {
    condition     = length(var.warning_percentages) > 0 && length(var.warning_percentages) <= 10 && alltrue([for percentage in var.warning_percentages : percentage >= 1 && percentage <= 99 && floor(percentage) == percentage])
    error_message = "warning_percentages needs 1 to 10 entries, each a whole number from 1 to 99."
  }
}

variable "log_retention_days" {
  description = "Retention of the function's log group in days."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Tags for every taggable resource."
  type        = map(string)
  default     = {}
}
