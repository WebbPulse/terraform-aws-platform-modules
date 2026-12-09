output "stripe_webhook_secret_parameter_name" {
  description = "Name of the SSM SecureString holding the Stripe webhook signing secret. Put the whsec_ value here out of band; the webhook handler reads it with GetParameter WithDecryption."
  value       = aws_ssm_parameter.stripe_webhook_secret.name
}

output "stripe_webhook_secret_parameter_arn" {
  description = "ARN of the Stripe webhook signing secret parameter."
  value       = aws_ssm_parameter.stripe_webhook_secret.arn
}

output "stripe_webhook_url" {
  description = "URL to register as this product and environment's Stripe webhook endpoint, api_base_url plus /billing/stripe/webhook. Null when api_base_url is null."
  value       = local.stripe_webhook_url
}

output "stripe_webhook_policy_arn" {
  description = "ARN of the managed policy that reads the signing secret. Attached to every service_role_names role; attach it elsewhere by ARN."
  value       = aws_iam_policy.stripe_webhook.arn
}

output "stripe_webhook_policy_json" {
  description = "The reader policy document, rendered, for merging into another document instead of attaching the managed policy."
  value       = data.aws_iam_policy_document.stripe_webhook.json
}
