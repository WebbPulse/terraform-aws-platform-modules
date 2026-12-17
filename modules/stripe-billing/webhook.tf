removed {
  from = stripe_webhook_endpoint.this

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_ssm_parameter.webhook_secret

  lifecycle {
    destroy = false
  }
}

check "deprecated_webhook_inputs_are_unset" {
  assert {
    condition = alltrue([
      for v in [var.stripe_webhook_url, var.stripe_webhook_secret_parameter_name, var.write_webhook_secret, var.webhook_events, var.webhook_api_version] : v == null
    ])
    error_message = "stripe_webhook_url, stripe_webhook_secret_parameter_name, write_webhook_secret, webhook_events and webhook_api_version are deprecated and ignored since 2.83.0: the Stripe provider keeps a webhook endpoint's signing secret in Terraform state, so the module no longer manages the endpoint. Register it in the Stripe dashboard and put its secret in SSM out of band, then remove these inputs from the module call."
  }
}
