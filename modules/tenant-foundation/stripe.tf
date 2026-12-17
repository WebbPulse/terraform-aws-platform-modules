resource "aws_ssm_parameter" "stripe_webhook_secret" {
  count = var.stripe_webhook_enabled ? 1 : 0

  name        = local.stripe_webhook_secret_parameter_name
  description = "Stripe webhook signing secret for ${local.name_prefix}. Set out of band from 1Password; Terraform seeds a placeholder and ignores the value."
  type        = "SecureString"
  tier        = "Standard"
  key_id      = "alias/aws/ssm"
  value       = "set-out-of-band"
  tags        = var.tags

  lifecycle {
    ignore_changes = [value]
  }
}

data "aws_iam_policy_document" "stripe_webhook" {
  count = var.stripe_webhook_enabled ? 1 : 0

  statement {
    sid       = "ReadStripeWebhookSecret"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [local.stripe_webhook_secret_parameter_arn]
  }
}

resource "aws_iam_policy" "stripe_webhook" {
  count = var.stripe_webhook_enabled ? 1 : 0

  name        = "${local.name_prefix}-stripe-webhook"
  description = "Read the ${local.name_prefix} Stripe webhook signing secret from SSM."
  policy      = data.aws_iam_policy_document.stripe_webhook[0].json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "stripe_webhook" {
  count = var.stripe_webhook_enabled ? length(var.service_role_names) : 0

  role       = var.service_role_names[count.index]
  policy_arn = aws_iam_policy.stripe_webhook[0].arn
}
