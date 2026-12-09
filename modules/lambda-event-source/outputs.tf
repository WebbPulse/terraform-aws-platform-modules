output "function_target" {
  description = "The call-level function name, ARN or alias ARN, with function_qualifier appended when that is set. A mapping whose event_sources entry sets its own function_name or function_qualifier is given the value in function_targets instead."
  value       = local.function_target
}

output "function_targets" {
  description = "The function name, ARN or alias ARN each mapping was given, keyed as event_sources was: the entry's own function_name and function_qualifier where set, the call's where null."
  value       = local.function_targets
}

output "event_source_mapping_uuids" {
  description = "UUID of each mapping, keyed as event_sources was. The UUID is what UpdateEventSourceMapping and the console take, and the only stable handle on a mapping, which has no name. It is the handle for pausing a source without destroying it."
  value       = { for key, mapping in aws_lambda_event_source_mapping.this : key => mapping.uuid }
}

output "event_source_mapping_arns" {
  description = "ARN of each mapping, keyed as event_sources was."
  value       = { for key, mapping in aws_lambda_event_source_mapping.this : key => mapping.arn }
}

output "event_source_mapping_function_arns" {
  description = "ARN of the function or alias each mapping invokes, as Lambda resolved it, keyed as event_sources was. A qualified ARN here confirms the mapping follows an alias."
  value       = { for key, mapping in aws_lambda_event_source_mapping.this : key => mapping.function_arn }
}

output "source_types" {
  description = "The source type of each entry, sqs, dynamodb or kinesis, as the module read it from the ARN."
  value       = local.source_types
}

output "policy_json" {
  description = "The least privilege policy document per entry: read on the source, kms:Decrypt on its key when kms_key_arn is set, and sqs:SendMessage or sns:Publish on the on failure destination when one is set. Already attached to role_name unless attach_role_policies is false."
  value       = local.policy_json
}
