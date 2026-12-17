moved {
  from = aws_iam_policy.stripe_webhook
  to   = aws_iam_policy.stripe_webhook[0]
}

removed {
  from = aws_ssm_parameter.stripe_webhook_secret

  lifecycle {
    destroy = false
  }
}
