resource "aws_cloudwatch_metric_alarm" "trip" {
  for_each = var.trip_points

  alarm_name          = "${local.function_name}-${each.key}"
  alarm_description   = "API ${var.api_id} took more than ${each.value.requests} requests in ${each.value.period_seconds} seconds. ${local.function_name} closes it within about a minute and sends its own alert."
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.requests
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarm_topic_arn]
  tags                = var.tags

  dynamic "metric_query" {
    for_each = { for index, name in local.metric_names : "m${index}" => name }

    content {
      id          = metric_query.key
      return_data = length(local.metric_names) == 1

      metric {
        namespace   = "AWS/ApiGateway"
        metric_name = metric_query.value
        period      = each.value.period_seconds
        stat        = "Sum"
        dimensions = {
          ApiId = var.api_id
          Stage = var.stage_name
        }
      }
    }
  }

  dynamic "metric_query" {
    for_each = length(local.metric_names) > 1 ? ["requests"] : []

    content {
      id          = metric_query.value
      expression  = "SUM(METRICS())"
      label       = "Requests"
      return_data = true
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${local.function_name}-errors"
  alarm_description   = "${local.function_name} is failing, so a flood may not be stopped. Read its log group."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.this.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 2
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
  tags                = var.tags
}

resource "aws_cloudwatch_metric_alarm" "stalled" {
  alarm_name          = "${local.function_name}-stalled"
  alarm_description   = "${local.function_name} has not run for 15 minutes, so a flood would not be stopped. Check its schedule rule."
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = aws_lambda_function.this.function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
  tags                = var.tags
}
