output "throttling_rate_limit" {
  description = "Default rate for the stage right now: the normal rate while open, zero while closed. Pass it to the stage instead of the input, or an apply reopens a closed API."
  value       = module.limits.throttling_rate_limit
}

output "throttling_burst_limit" {
  description = "Default burst for the stage right now. Pass it to the stage instead of the input."
  value       = module.limits.throttling_burst_limit
}

output "route_settings" {
  description = "Route settings for the stage right now, in http-api's shape: every route_settings and protected_routes key, with the same keys whether open or closed. Pass it to the stage instead of the input."
  value       = module.limits.route_settings
}

output "mode" {
  description = "open, cooling or month, as of this plan's refresh."
  value       = module.limits.mode
}

output "function_name" {
  description = "The breaker function. Its schedule runs it; nobody needs to invoke it."
  value       = aws_lambda_function.this.function_name
}

output "function_arn" {
  description = "ARN of the breaker function."
  value       = aws_lambda_function.this.arn
}

output "role_arn" {
  description = "ARN of the function's execution role."
  value       = aws_iam_role.this.arn
}

output "state_parameter_name" {
  description = "SSM parameter holding the breaker's state."
  value       = aws_ssm_parameter.state.name
}

output "log_group_name" {
  description = "The function's log group. Each alert also writes one breaker_alert JSON line."
  value       = aws_cloudwatch_log_group.this.name
}

output "alarm_names" {
  description = "Every alarm the module creates, sorted: one per trip point, then errors and stalled."
  value = sort(concat(
    [for alarm in aws_cloudwatch_metric_alarm.trip : alarm.alarm_name],
    [aws_cloudwatch_metric_alarm.errors.alarm_name, aws_cloudwatch_metric_alarm.stalled.alarm_name],
  ))
}
