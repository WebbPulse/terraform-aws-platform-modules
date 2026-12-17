moved {
  from = aws_ssm_parameter.stripe_webhook_secret
  to   = aws_ssm_parameter.stripe_webhook_secret[0]
}

moved {
  from = aws_iam_policy.stripe_webhook
  to   = aws_iam_policy.stripe_webhook[0]
}
