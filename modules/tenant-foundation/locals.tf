data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  name_prefix = "${var.product}-${var.environment}"

  partition  = data.aws_partition.current.partition
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  principal_org_id = "$${aws:PrincipalTag/org_id}"
  org_id_pattern   = "??????????????????????????"

  product_tag_key = "webbpulse:product"
  org_id_tag_key  = "webbpulse:org_id"

  kms_alias_prefix   = "alias/${local.name_prefix}/org/"
  kms_key_arn_any    = "arn:${local.partition}:kms:${local.region}:${local.account_id}:key/*"
  kms_alias_arn_glob = "arn:${local.partition}:kms:${local.region}:${local.account_id}:${local.kms_alias_prefix}*"

  stripe_webhook_secret_parameter_name = coalesce(var.stripe_webhook_secret_parameter_name, "/${var.product}/${var.environment}/stripe/webhook-signing-secret")
  stripe_webhook_url                   = var.api_base_url == null ? null : "${var.api_base_url}/billing/stripe/webhook"

  metering_enabled = var.metering != null
}
