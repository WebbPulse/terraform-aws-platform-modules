data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  name_prefix = "${var.product}-${var.environment}"

  stripe_webhook_secret_parameter_name = coalesce(var.stripe_webhook_secret_parameter_name, "/${var.product}/${var.environment}/stripe/webhook-signing-secret")
  stripe_webhook_secret_parameter_arn  = "arn:${data.aws_partition.current.partition}:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter${local.stripe_webhook_secret_parameter_name}"
  stripe_webhook_url                   = var.api_base_url == null ? null : "${var.api_base_url}/billing/stripe/webhook"
}
