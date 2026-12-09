resource "aws_ssm_parameter" "stripe_webhook_secret" {
  name        = local.stripe_webhook_secret_parameter_name
  description = "Stripe webhook signing secret for ${local.name_prefix}. Set out of band from 1Password; Terraform seeds a placeholder and ignores the value."
  type        = "SecureString"
  tier        = "Standard"
  value       = "set-out-of-band"
  tags        = var.tags

  lifecycle {
    ignore_changes = [value]
  }
}
