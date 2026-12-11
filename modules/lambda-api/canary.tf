resource "aws_cloudwatch_metric_alarm" "canary_errors" {
  count = var.canary_enabled ? 1 : 0

  alarm_name          = local.canary_error_alarm_name
  alarm_description   = "Error rate of ${local.api_function_name}:${var.alias_name} above ${var.canary_alarm_thresholds.error_rate_percent}% during a canary deployment; CodeDeploy rolls the alias back while it is in alarm."
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.canary_alarm_thresholds.error_rate_percent
  evaluation_periods  = var.canary_alarm_thresholds.evaluation_periods
  datapoints_to_alarm = var.canary_alarm_thresholds.evaluation_periods
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "error_rate"
    expression  = "IF(invocations > 0, 100 * errors / invocations, 0)"
    label       = "Error rate (%)"
    return_data = true
  }

  metric_query {
    id = "errors"

    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Errors"
      period      = var.canary_alarm_thresholds.period_seconds
      stat        = "Sum"
      dimensions  = local.canary_alarm_dimensions
    }
  }

  metric_query {
    id = "invocations"

    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Invocations"
      period      = var.canary_alarm_thresholds.period_seconds
      stat        = "Sum"
      dimensions  = local.canary_alarm_dimensions
    }
  }

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "canary_latency" {
  count = var.canary_enabled && var.canary_alarm_thresholds.p99_alarm ? 1 : 0

  alarm_name          = local.canary_latency_alarm_name
  alarm_description   = "p99 duration of ${local.api_function_name}:${var.alias_name} above ${var.canary_alarm_thresholds.p99_duration_ms} ms during a canary deployment; CodeDeploy rolls the alias back while it is in alarm."
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  dimensions          = local.canary_alarm_dimensions
  extended_statistic  = "p99"
  period              = var.canary_alarm_thresholds.period_seconds
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.canary_alarm_thresholds.p99_duration_ms
  evaluation_periods  = var.canary_alarm_thresholds.evaluation_periods
  datapoints_to_alarm = var.canary_alarm_thresholds.evaluation_periods
  treat_missing_data  = "notBreaching"

  tags = local.tags
}

resource "aws_iam_role" "canary" {
  count = var.canary_enabled ? 1 : 0

  name                 = local.canary_role_name
  permissions_boundary = var.api_role.permissions_boundary

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "codedeploy.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "canary" {
  count = var.canary_enabled ? 1 : 0

  name = "lambda-api-canary"
  role = aws_iam_role.canary[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ShiftAliasTraffic"
        Effect   = "Allow"
        Action   = ["lambda:GetAlias", "lambda:UpdateAlias", "lambda:GetProvisionedConcurrencyConfig"]
        Resource = ["${local.deploy_function_arn_prefix}${local.api_function_name}", "${local.deploy_function_arn_prefix}${local.api_function_name}:${var.alias_name}"]
      },
      {
        Sid      = "ReadAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_codedeploy_app" "canary" {
  count = var.canary_enabled ? 1 : 0

  name             = local.canary_application_name
  compute_platform = "Lambda"

  tags = local.tags
}

resource "aws_codedeploy_deployment_config" "canary" {
  count = var.canary_enabled ? 1 : 0

  deployment_config_name = local.canary_deployment_config_name
  compute_platform       = "Lambda"

  traffic_routing_config {
    type = var.canary_steps.type == "linear" ? "TimeBasedLinear" : "TimeBasedCanary"

    dynamic "time_based_canary" {
      for_each = var.canary_steps.type == "canary" ? [1] : []

      content {
        percentage = var.canary_steps.percentage
        interval   = var.canary_steps.interval_minutes
      }
    }

    dynamic "time_based_linear" {
      for_each = var.canary_steps.type == "linear" ? [1] : []

      content {
        percentage = var.canary_steps.percentage
        interval   = var.canary_steps.interval_minutes
      }
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_codedeploy_deployment_group" "canary" {
  count = var.canary_enabled ? 1 : 0

  app_name               = aws_codedeploy_app.canary[0].name
  deployment_group_name  = var.alias_name
  service_role_arn       = aws_iam_role.canary[0].arn
  deployment_config_name = aws_codedeploy_deployment_config.canary[0].id

  deployment_style {
    deployment_option = "WITH_TRAFFIC_CONTROL"
    deployment_type   = "BLUE_GREEN"
  }

  alarm_configuration {
    enabled = true
    alarms  = local.canary_alarm_names
  }

  auto_rollback_configuration {
    enabled = true
    events  = ["DEPLOYMENT_FAILURE", "DEPLOYMENT_STOP_ON_ALARM"]
  }

  tags = local.tags

  depends_on = [
    aws_iam_role_policy.canary,
    aws_cloudwatch_metric_alarm.canary_errors,
    aws_cloudwatch_metric_alarm.canary_latency,
  ]
}
