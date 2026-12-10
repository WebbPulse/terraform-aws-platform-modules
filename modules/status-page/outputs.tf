output "page_url" {
  description = "Public URL of the status page: https:// plus domain, or the CloudFront hostname when domain is null."
  value       = module.frontend.frontend_url
}

output "bucket_name" {
  description = "S3 bucket the generator publishes the page into."
  value       = module.frontend.bucket_name
}

output "bucket_arn" {
  description = "ARN of the page bucket."
  value       = module.frontend.bucket_arn
}

output "distribution_id" {
  description = "CloudFront distribution id serving the page."
  value       = module.frontend.distribution_id
}

output "distribution_arn" {
  description = "ARN of the CloudFront distribution."
  value       = module.frontend.distribution_arn
}

output "distribution_domain_name" {
  description = "CloudFront hostname, the alias target for a record written in a zone this module does not manage."
  value       = module.frontend.distribution_domain_name
}

output "distribution_hosted_zone_id" {
  description = "Route 53 hosted zone id of the CloudFront distribution, for an alias record written elsewhere."
  value       = module.frontend.distribution_hosted_zone_id
}

output "function_name" {
  description = "Name of the generator Lambda, which a deploy pipeline passes to UpdateFunctionCode."
  value       = module.generator.function_name
}

output "function_arn" {
  description = "ARN of the generator Lambda."
  value       = module.generator.function_arn
}

output "role_name" {
  description = "Name of the generator's execution role."
  value       = module.generator.role_name
}

output "role_arn" {
  description = "ARN of the generator's execution role."
  value       = module.generator.role_arn
}

output "log_group_name" {
  description = "CloudWatch log group of the generator."
  value       = module.generator.log_group_name
}

output "table_name" {
  description = "Name of the incidents table."
  value       = module.incidents.table_names[local.table_key]
}

output "table_arn" {
  description = "ARN of the incidents table."
  value       = module.incidents.table_arns[local.table_key]
}

output "handler_environment" {
  description = "The STATUS_PAGE_* environment the module hands the generator, the contract the webbpulse-python handler builds against."
  value       = local.handler_environment
}

output "alarm_rule_names" {
  description = "EventBridge rule names keyed by component key, one per component, each matching state changes of that component's alarms."
  value       = { for key, rule in aws_cloudwatch_event_rule.alarm_state : key => rule.name }
}

output "refresh_rule_name" {
  description = "Name of the scheduled refresh rule, null when refresh_schedule_expression is null."
  value       = one(aws_cloudwatch_event_rule.refresh[*].name)
}

output "operator_endpoint_url" {
  description = "The generator's Function URL operators post incident notes to with SigV4, null when operator_endpoint_enabled is false."
  value       = one(aws_lambda_function_url.operator[*].function_url)
}

output "operator_policy_json" {
  description = "IAM policy granting lambda:InvokeFunctionUrl with AWS_IAM auth and lambda:InvokeFunction on the generator; attach it to the operator role that posts incident notes."
  value       = data.aws_iam_policy_document.operator.json
}

output "generator_alarm_names" {
  description = "Names of the generator's errors and throttles alarms, empty when generator_alarms.enabled is false."
  value       = try(module.generator_alarms[0].alarm_names, [])
}

output "generator_alarm_topic_arn" {
  description = "ARN of the SNS topic the generator alarms publish to, null when generator_alarms.enabled is false."
  value       = try(module.generator_alarms[0].sns_topic_arn, null)
}
