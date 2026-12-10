resource "aws_cloudwatch_event_rule" "alarm_state" {
  for_each = var.components

  name        = "${var.name}-${each.key}"
  description = "State changes of the ${each.value.name} alarms on the ${var.name} status page."

  event_pattern = jsonencode({
    source        = ["aws.cloudwatch"]
    "detail-type" = ["CloudWatch Alarm State Change"]
    resources     = each.value.alarm_arns
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "alarm_state" {
  for_each = var.components

  rule      = aws_cloudwatch_event_rule.alarm_state[each.key].name
  target_id = "generator"
  arn       = module.generator.function_arn
}

resource "aws_lambda_permission" "alarm_state" {
  for_each = var.components

  statement_id  = "AllowAlarmState-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = module.generator.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.alarm_state[each.key].arn
}

resource "aws_cloudwatch_event_rule" "refresh" {
  count = var.refresh_schedule_expression == null ? 0 : 1

  name                = "${var.name}-refresh"
  description         = "Scheduled re-render of the ${var.name} status page."
  schedule_expression = var.refresh_schedule_expression

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "refresh" {
  count = var.refresh_schedule_expression == null ? 0 : 1

  rule      = aws_cloudwatch_event_rule.refresh[0].name
  target_id = "generator"
  arn       = module.generator.function_arn
  input     = local.refresh_input
}

resource "aws_lambda_permission" "refresh" {
  count = var.refresh_schedule_expression == null ? 0 : 1

  statement_id  = "AllowScheduledRefresh"
  action        = "lambda:InvokeFunction"
  function_name = module.generator.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.refresh[0].arn
}
