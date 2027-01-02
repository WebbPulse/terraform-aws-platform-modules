output "function_name" {
  description = "Name of the function that watches the bucket."
  value       = aws_lambda_function.this.function_name
}

output "state_parameter_name" {
  description = "SSM parameter whose JSON value has tripped set to true while downloads are paused. Lets an application explain the pause."
  value       = aws_ssm_parameter.state.name
}

output "state_parameter_arn" {
  description = "ARN of the state parameter, for an application's read grant."
  value       = aws_ssm_parameter.state.arn
}

output "deny_policy_arn" {
  description = "ARN of the policy attached to each reader role while downloads are paused."
  value       = aws_iam_policy.deny_signed_downloads.arn
}
