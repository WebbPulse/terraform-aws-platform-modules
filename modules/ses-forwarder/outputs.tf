output "function_arn" {
  description = "ARN of the forwarder function, for the receipt rule's Lambda action."
  value       = aws_lambda_function.this.arn
}

output "function_name" {
  description = "Name of the forwarder function."
  value       = aws_lambda_function.this.function_name
}

output "role_arn" {
  description = "ARN of the function's execution role."
  value       = aws_iam_role.this.arn
}

output "log_group_name" {
  description = "The function's log group, where each message writes one forward_* JSON line."
  value       = aws_cloudwatch_log_group.this.name
}

output "routes_parameter_name" {
  description = "SSM parameter holding the routing document, edited in place to add or change routes."
  value       = aws_ssm_parameter.routes.name
}

output "routes_parameter_arn" {
  description = "ARN of the routing parameter."
  value       = aws_ssm_parameter.routes.arn
}

output "sending_identity_arn" {
  description = "SES identity ARN the role may send as."
  value       = local.sending_identity_arn
}

output "lambda_permission_id" {
  description = "Id of the permission letting SES invoke the function; a receipt rule depends on it so SES can validate the action at create."
  value       = aws_lambda_permission.ses.id
}
