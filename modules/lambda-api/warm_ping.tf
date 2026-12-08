resource "aws_cloudwatch_event_rule" "warm_ping" {
  count = var.warm_ping ? 1 : 0

  name                = local.warm_ping_rule_name
  description         = "Keeps one execution environment of ${var.function_name}:${var.alias_name} initialised by invoking ${var.warm_ping_path}."
  schedule_expression = var.warm_ping_schedule_expression

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "warm_ping" {
  count = var.warm_ping ? 1 : 0

  rule      = aws_cloudwatch_event_rule.warm_ping[0].name
  target_id = "warm-ping"
  arn       = aws_lambda_alias.api.arn
  input     = local.warm_ping_input

  depends_on = [aws_lambda_permission.warm_ping]
}

resource "aws_lambda_permission" "warm_ping" {
  count = var.warm_ping ? 1 : 0

  statement_id  = "AllowWarmPingInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  qualifier     = aws_lambda_alias.api.name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.warm_ping[0].arn
}
