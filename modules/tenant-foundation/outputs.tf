output "tenant_access_role_arn" {
  description = "ARN of the tenant-access role. The API assumes it with one session tag, org_id=<org_id>, and the session reaches only that org's items, objects and KMS key. This is the role_arn scoped_session_dependency takes."
  value       = aws_iam_role.tenant_access.arn
}

output "tenant_access_role_name" {
  description = "Name of the tenant-access role, for attaching further org-fenced policies."
  value       = aws_iam_role.tenant_access.name
}

output "tenant_access_policy_json" {
  description = "The tenant-access role's inline policy document, rendered, with the aws:PrincipalTag/org_id policy variables left for IAM to resolve per session."
  value       = data.aws_iam_policy_document.tenant_access.json
}

output "service_policy_arn" {
  description = "ARN of the managed service policy: create, alias, rotate and shred this product's per-org KMS keys, and read the Stripe webhook signing secret. Attached to every service_role_names role; attach it elsewhere by ARN."
  value       = aws_iam_policy.service.arn
}

output "service_policy_json" {
  description = "The service policy document, rendered, for review in a plan or for merging into another document."
  value       = data.aws_iam_policy_document.service.json
}

output "kms_alias_prefix" {
  description = "Alias prefix every per-org key lives under, alias/<product>-<environment>/org/, with a trailing slash. TenantKeyring appends the org_id."
  value       = local.kms_alias_prefix
}

output "kms_key_tag_keys" {
  description = "Tag keys TenantKeyring must set on CreateKey: product carries the product key, org_id carries the org's ULID. The service policy refuses a CreateKey without both."
  value = {
    product = local.product_tag_key
    org_id  = local.org_id_tag_key
  }
}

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

output "metering_schedule_arns" {
  description = "ARNs of the EventBridge Scheduler schedules, keyed usage-report and usage-reconcile. Empty when metering is null."
  value       = { for key, schedule in aws_scheduler_schedule.metering : key => schedule.arn }
}

output "metering_scheduler_role_arn" {
  description = "ARN of the role EventBridge Scheduler assumes to invoke the metering functions. Null when metering is null."
  value       = try(aws_iam_role.scheduler[0].arn, null)
}
