resource "aws_ssm_parameter" "stripe_webhook_secret" {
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
  statement {
    sid       = "ReadStripeWebhookSecret"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [local.stripe_webhook_secret_parameter_arn]
  }
}

resource "aws_iam_policy" "stripe_webhook" {
  name        = "${local.name_prefix}-stripe-webhook"
  description = "Read the ${local.name_prefix} Stripe webhook signing secret from SSM."
  policy      = data.aws_iam_policy_document.stripe_webhook.json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "stripe_webhook" {
  count = length(var.service_role_names)

  role       = var.service_role_names[count.index]
  policy_arn = aws_iam_policy.stripe_webhook.arn
}
