resource "stripe_webhook_endpoint" "this" {
  url            = var.stripe_webhook_url
  enabled_events = var.webhook_events
  api_version    = var.webhook_api_version
  description    = "${local.name_prefix} billing webhook, managed by Terraform"
  metadata       = local.metadata

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }
  }
}

resource "aws_ssm_parameter" "webhook_secret" {
  count = var.write_webhook_secret ? 1 : 0

  name             = var.stripe_webhook_secret_parameter_name
  type             = "SecureString"
  tier             = "Standard"
  key_id           = "alias/aws/ssm"
  overwrite        = true
  value_wo         = stripe_webhook_endpoint.this.secret
  value_wo_version = parseint(substr(sha256(stripe_webhook_endpoint.this.id), 0, 12), 16)

  lifecycle {
    ignore_changes = [description, tags]
  }
}
