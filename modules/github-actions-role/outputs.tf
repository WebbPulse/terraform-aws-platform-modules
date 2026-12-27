output "role_arn" {
  description = "ARN of the deploy role. Set it as the AWS_DEPLOY_ROLE_ARN variable on the GitHub environment and pass it to aws-actions/configure-aws-credentials as role-to-assume."
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "Name of the deploy role, for aws_iam_role_policy_attachment or extra aws_iam_role_policy resources outside this module."
  value       = aws_iam_role.this.name
}

output "oidc_provider_arn" {
  description = "ARN of the token.actions.githubusercontent.com OIDC provider the role trusts, whether created here or passed in."
  value       = local.oidc_provider_arn
}

output "managed_policy_arns" {
  description = "ARNs of the managed policies this module creates and attaches, keyed by preset name (lambda_image_deploy, lambda_zip_deploy, lambda_invoke_aliases, ecr_push, spa_deploy, codeartifact_read, lambda_artifact_upload) or managed_statements. Only enabled ones appear."
  value       = { for key, policy in aws_iam_policy.this : key => policy.arn }
}

output "preset_policy_attachment_ids" {
  description = "IDs of the role policy attachments for the managed policies this module creates, keyed like managed_policy_arns: by preset name or managed_statements. Only enabled ones appear. Reference it, or add depends_on on it, to order a consumer's own policy changes after the module's grants land, so a deploy running mid-apply is not briefly denied."
  value       = { for key, attachment in aws_iam_role_policy_attachment.this : key => attachment.id }
}

output "lambda_artifact_bucket_name" {
  description = "Name of the account's Lambda artifact bucket, webbpulse-lambda-artifacts-<account>-<region>, as lambda_artifact_upload resolved it. Pass it wherever the product names the bucket, such as lambda-api's artifact bucket, instead of rebuilding the convention. Null when lambda_artifact_upload is null."
  value       = local.lambda_artifact_bucket_name
}

output "subjects" {
  description = "Every OIDC subject claim the trust policy admits: subjects followed by the subjects repository rendered, duplicates dropped."
  value       = local.all_subjects
}
