output "stripe_webhook_secret_parameter_name" {
  description = "Name of the SSM SecureString the webhook handler reads the Stripe signing secret from, with GetParameter WithDecryption. Since 2.83.0 the module only names it: the consumer creates the SecureString and puts the whsec_ value in it out of band, so the value never enters Terraform state. Null when stripe_webhook_enabled is false."
  value       = var.stripe_webhook_enabled ? local.stripe_webhook_secret_parameter_name : null
}

output "stripe_webhook_secret_parameter_arn" {
  description = "ARN of the Stripe webhook signing secret parameter, the one the reader policy grants. The module does not create the parameter. Null when stripe_webhook_enabled is false."
  value       = var.stripe_webhook_enabled ? local.stripe_webhook_secret_parameter_arn : null
}

output "stripe_webhook_url" {
  description = "URL to register as this product and environment's Stripe webhook endpoint, api_base_url plus /billing/stripe/webhook. Null when api_base_url is null or stripe_webhook_enabled is false."
  value       = local.stripe_webhook_url
}

output "stripe_webhook_policy_arn" {
  description = "ARN of the managed policy that reads the signing secret. Attached to every service_role_names role; attach it elsewhere by ARN. Null when stripe_webhook_enabled is false."
  value       = one(aws_iam_policy.stripe_webhook[*].arn)
}

output "stripe_webhook_policy_json" {
  description = "The reader policy document, rendered, for merging into another document instead of attaching the managed policy. Null when stripe_webhook_enabled is false."
  value       = one(data.aws_iam_policy_document.stripe_webhook[*].json)
}

output "pooled_key_arn" {
  description = "ARN of the pooled tenant KMS key, exactly one per product and environment, rotation off. Wrap and unwrap org KEKs under it with encryption context org_id and product."
  value       = aws_kms_key.pooled.arn
}

output "pooled_key_id" {
  description = "Key ID of the pooled tenant KMS key."
  value       = aws_kms_key.pooled.key_id
}

output "pooled_key_alias_name" {
  description = "Alias of the pooled tenant KMS key, alias/<product>-<environment>/tenant."
  value       = aws_kms_alias.pooled.name
}

output "key_store_table_name" {
  description = "Name of the key-store table holding the wrapped KEKs at pk <org_id>#KEK, sk <version>. Deleting an org's items crypto-shreds it once the 7-day PITR window ages out."
  value       = aws_dynamodb_table.key_store.name
}

output "key_store_table_arn" {
  description = "ARN of the key-store table."
  value       = aws_dynamodb_table.key_store.arn
}

output "key_service_policy_arn" {
  description = "ARN of the key-service policy. Attached to every key_service_role_names role; attach it elsewhere by ARN."
  value       = aws_iam_policy.key_service.arn
}

output "key_service_policy_json" {
  description = "The key-service policy document, rendered, for merging into another document instead of attaching the managed policy."
  value       = local.key_service_policy_json
}

output "tenant_access_role_arn" {
  description = "ARN of the tenant-access role, to assume with the session tag org_id. Null when tenant_access_role is null."
  value       = one(aws_iam_role.tenant_access[*].arn)
}

output "tenant_access_role_name" {
  description = "Name of the tenant-access role. Null when tenant_access_role is null."
  value       = one(aws_iam_role.tenant_access[*].name)
}
