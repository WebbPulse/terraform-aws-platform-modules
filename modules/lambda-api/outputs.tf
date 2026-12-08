output "function_name" {
  description = "Name of the API function, for an alarm dimension or a log query."
  value       = aws_lambda_function.api.function_name
}

output "function_arn" {
  description = "Unqualified ARN of the API function."
  value       = aws_lambda_function.api.arn
}

output "version" {
  description = "Version the alias points at, the one serving traffic."
  value       = aws_lambda_alias.api.function_version
}

output "alias_name" {
  description = "Name of the API function's alias. Pass it to the http-api module as the integration's lambda_qualifier."
  value       = aws_lambda_alias.api.name
}

output "alias_arn" {
  description = "Qualified ARN of the API function's alias, for an invoke from another service."
  value       = aws_lambda_alias.api.arn
}

output "alias_invoke_arn" {
  description = "Invoke ARN of the API function's alias. Pass it to the http-api module as the integration's lambda_invoke_arn."
  value       = aws_lambda_alias.api.invoke_arn
}

output "http_api_integration" {
  description = "The three integration fields the http-api module needs to invoke the alias, ready to drop into its integrations map: integrations = { legacy = module.api_lambda.http_api_integration }."
  value = {
    lambda_function_name = aws_lambda_function.api.function_name
    lambda_invoke_arn    = aws_lambda_alias.api.invoke_arn
    lambda_qualifier     = aws_lambda_alias.api.name
  }
}

output "log_group_name" {
  description = "Name of the API function's log group."
  value       = aws_cloudwatch_log_group.api.name
}

output "log_group_arn" {
  description = "ARN of the API function's log group."
  value       = aws_cloudwatch_log_group.api.arn
}

output "role_name" {
  description = "Name of the execution role, derived from role_arn, that policy_arns were attached to."
  value       = local.role_name
}

output "worker_function_name" {
  description = "Name of the worker function, null without a worker."
  value       = one(aws_lambda_function.worker[*].function_name)
}

output "worker_function_arn" {
  description = "Unqualified ARN of the worker function, null without a worker."
  value       = one(aws_lambda_function.worker[*].arn)
}

output "worker_version" {
  description = "Version the worker's alias points at, null without a worker."
  value       = one(aws_lambda_alias.worker[*].function_version)
}

output "worker_alias_arn" {
  description = "Qualified ARN of the worker's alias, null without a worker. Wire event source mappings, schedules and destinations to this rather than the unqualified function, so they move with each deploy."
  value       = one(aws_lambda_alias.worker[*].arn)
}

output "worker_alias_invoke_arn" {
  description = "Invoke ARN of the worker's alias, null without a worker."
  value       = one(aws_lambda_alias.worker[*].invoke_arn)
}

output "worker_log_group_name" {
  description = "Name of the worker's log group, null without a worker."
  value       = one(aws_cloudwatch_log_group.worker[*].name)
}

output "worker_log_group_arn" {
  description = "ARN of the worker's log group, null without a worker."
  value       = one(aws_cloudwatch_log_group.worker[*].arn)
}

output "warm_ping_rule_arn" {
  description = "ARN of the EventBridge rule that pings the alias, null when warm_ping is off."
  value       = one(aws_cloudwatch_event_rule.warm_ping[*].arn)
}

output "warm_ping_input" {
  description = "The event the warm ping sends, null when warm_ping is off."
  value       = var.warm_ping ? local.warm_ping_input : null
}

output "pruner_function_name" {
  description = "Name of the version pruner, null when prune_versions is off. Invoke it by hand to prune at once."
  value       = one(aws_lambda_function.pruner[*].function_name)
}

output "pruner_log_group_name" {
  description = "Log group of the version pruner, null when prune_versions is off. A run that could not delete a version logs a line with level ERROR."
  value       = one(aws_cloudwatch_log_group.pruner[*].name)
}
