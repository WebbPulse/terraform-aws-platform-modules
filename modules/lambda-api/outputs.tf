output "function_name" {
  description = "Name of the API function, for an alarm dimension or a log query."
  value       = local.api_function.function_name
}

output "function_arn" {
  description = "Unqualified ARN of the API function."
  value       = local.api_function.arn
}

output "code_delivery" {
  description = "Who moves the code: ci or terraform."
  value       = var.code_delivery
}

output "version" {
  description = "Version the API alias pointed at when Terraform last read it. With code_delivery ci this lags the deploy job until the next refresh."
  value       = local.api_alias.function_version
}

output "alias_name" {
  description = "Name of the API function's alias. Pass it to the http-api module as the integration's lambda_qualifier."
  value       = local.api_alias.name
}

output "alias_arn" {
  description = "Qualified ARN of the API function's alias, for an invoke from another service."
  value       = local.api_alias.arn
}

output "alias_invoke_arn" {
  description = "Invoke ARN of the API function's alias. Pass it to the http-api module as the integration's lambda_invoke_arn."
  value       = local.api_alias.invoke_arn
}

output "http_api_integration" {
  description = "The integration fields the http-api module needs to invoke the alias, ready to drop into its integrations map: integrations = { app = module.api_lambda.http_api_integration }."
  value = {
    lambda_function_name           = local.api_function.function_name
    lambda_invoke_arn              = local.api_alias.invoke_arn
    lambda_qualifier               = local.api_alias.name
    lambda_permission_statement_id = var.lambda_permission_statement_id
  }
}

output "log_group_name" {
  description = "Name of the API function's log group."
  value       = aws_cloudwatch_log_group.this["api"].name
}

output "log_group_arn" {
  description = "ARN of the API function's log group."
  value       = aws_cloudwatch_log_group.this["api"].arn
}

output "role_name" {
  description = "Name of the API function's execution role."
  value       = aws_iam_role.this["api"].name
}

output "role_arn" {
  description = "ARN of the API function's execution role."
  value       = aws_iam_role.this["api"].arn
}

output "worker_role_name" {
  description = "Name of the role shared by every worker that sets no role of its own, null without workers. Attach an event source's read grants to the role_name in the workers output, which is the role that worker runs as."
  value       = try(aws_iam_role.this["worker"].name, null)
}

output "worker_role_arn" {
  description = "ARN of the role shared by every worker that sets no role of its own, null without workers."
  value       = try(aws_iam_role.this["worker"].arn, null)
}

output "workers" {
  description = "Per worker key: function_name, function_arn, alias_arn, alias_invoke_arn, version, extra_alias_arns (alias name to ARN), role_name and role_arn of the role the worker runs as, its own or the shared one, log_group_name, and http_api_integration, the fields the http-api module's integrations map needs to invoke the worker's alias. Wire event source mappings to alias_arn or an extra alias, never the unqualified function."
  value = {
    for k, w in var.workers : k => {
      function_name    = local.function_resources[k].function_name
      function_arn     = local.function_resources[k].arn
      alias_arn        = local.alias_resources["${k}/${var.alias_name}"].arn
      alias_invoke_arn = local.alias_resources["${k}/${var.alias_name}"].invoke_arn
      version          = local.alias_resources["${k}/${var.alias_name}"].function_version
      extra_alias_arns = { for a in w.extra_aliases : a => local.alias_resources["${k}/${a}"].arn }
      role_name        = aws_iam_role.this[local.functions[k].role_key].name
      role_arn         = aws_iam_role.this[local.functions[k].role_key].arn
      log_group_name   = aws_cloudwatch_log_group.this[k].name
      http_api_integration = {
        lambda_function_name           = local.function_resources[k].function_name
        lambda_invoke_arn              = local.alias_resources["${k}/${var.alias_name}"].invoke_arn
        lambda_qualifier               = local.alias_resources["${k}/${var.alias_name}"].name
        lambda_permission_statement_id = null
      }
    }
  }
}

output "deploy_targets" {
  description = "Function name to the alias names the deploy job moves after publishing it: alias_name first, then the worker's extra_aliases."
  value       = local.deploy_targets
}

output "deploy_policy_json" {
  description = "Policy for the deploy job's role: UpdateFunctionCode, PublishVersion, GetFunction and GetFunctionConfiguration on every function and its versions, GetAlias and UpdateAlias on every function and alias in deploy_targets, all on ARNs built from the function names rather than the function resources, so a function that does not exist yet reads as ResourceNotFoundException instead of AccessDeniedException; and s3:GetObject and GetObjectVersion under the artifact prefix. Attach it in the plane that owns the deploy role."
  value       = local.deploy_policy_json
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

output "settings_publisher_function_name" {
  description = "Name of the settings publisher, null when publish_settings_changes is off."
  value       = one(aws_lambda_function.settings_publisher[*].function_name)
}

output "settings_publisher_log_group_name" {
  description = "Log group of the settings publisher, null when publish_settings_changes is off. Each run logs one line naming the settings that changed, never their values."
  value       = one(aws_cloudwatch_log_group.settings_publisher[*].name)
}

output "dynamodb_access_policy_json" {
  description = "The policy each role's dynamodb_access renders, keyed api, worker, or worker-<key> for a worker with its own role. A role whose dynamodb_access names no table is absent."
  value       = local.dynamodb_access_policy_json
}

output "dynamodb_access_policy_arns" {
  description = "ARN of the <role name>-dynamodb-access managed policy attached to each role, keyed api, worker, or worker-<key> for a worker with its own role. A role whose dynamodb_access names no table is absent."
  value       = { for role_key, policy in aws_iam_policy.dynamodb_access : role_key => policy.arn }
}

output "canary" {
  description = "With canary_enabled, what the deploy job needs to shift the API alias through CodeDeploy instead of update-alias: application_name, deployment_group_name, deployment_config_name, function_name, alias_name and alarm_names. Null when canary_enabled is off."
  value = var.canary_enabled ? {
    application_name       = aws_codedeploy_app.canary[0].name
    deployment_group_name  = aws_codedeploy_deployment_group.canary[0].deployment_group_name
    deployment_config_name = aws_codedeploy_deployment_config.canary[0].deployment_config_name
    function_name          = local.api_function_name
    alias_name             = var.alias_name
    alarm_names            = local.canary_alarm_names
  } : null
}
