data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  partition     = data.aws_partition.current.partition
  region        = data.aws_region.current.region
  function_name = "${var.name}-api-cost-breaker"

  metric_names = var.protocol_type == "HTTP" ? ["Count"] : ["ConnectCount", "MessageCount"]

  stage_arns = [
    for stage in distinct([var.stage_name, urlencode(var.stage_name)]) :
    "arn:${local.partition}:apigateway:${local.region}::/apis/${var.api_id}/stages/${stage}"
  ]
}

module "limits" {
  source = "./limits"

  state_json             = aws_ssm_parameter.state.insecure_value
  throttling_rate_limit  = var.throttling_rate_limit
  throttling_burst_limit = var.throttling_burst_limit
  route_settings         = var.route_settings
  protected_routes       = var.protected_routes
}

resource "aws_ssm_parameter" "state" {
  name           = "/${var.name}/api-cost-breaker/state"
  description    = "State of ${local.function_name}. The function writes it and Terraform only reads it. Do not edit it by hand; raise reopen_generation to reopen the API."
  type           = "String"
  tier           = "Standard"
  insecure_value = jsonencode({ mode = "open" })
  tags           = var.tags

  lifecycle {
    ignore_changes = [insecure_value]
  }
}

data "archive_file" "breaker" {
  type        = "zip"
  source_file = "${path.module}/lambda/breaker/breaker.py"
  output_path = "${path.module}/.build/breaker.zip"
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_iam_role" "this" {
  name = local.function_name
  tags = var.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "this" {
  name = "api-cost-breaker"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "WriteOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.this.arn}:*"
      },
      {
        Sid      = "ChangeOwnStage"
        Effect   = "Allow"
        Action   = ["apigateway:GET", "apigateway:PATCH"]
        Resource = local.stage_arns
      },
      {
        Sid      = "KeepOwnState"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:PutParameter"]
        Resource = aws_ssm_parameter.state.arn
      },
      {
        Sid      = "ReadOwnAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = [for alarm in aws_cloudwatch_metric_alarm.trip : alarm.arn]
      },
      {
        Sid      = "CountRequests"
        Effect   = "Allow"
        Action   = ["cloudwatch:GetMetricData"]
        Resource = "*"
      },
      {
        Sid      = "SendAlerts"
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = var.alarm_topic_arn
      },
    ]
  })
}

resource "aws_lambda_function" "this" {
  function_name = local.function_name
  description   = "Closes API ${var.api_id} when it is flooded, and reopens it after a cool-down."
  role          = aws_iam_role.this.arn

  filename         = data.archive_file.breaker.output_path
  source_code_hash = data.archive_file.breaker.output_base64sha256
  handler          = "breaker.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  memory_size      = 256
  timeout          = 30
  tags             = var.tags

  reserved_concurrent_executions = 1

  environment {
    variables = {
      BREAKER_NAME          = var.name
      API_ID                = var.api_id
      STAGE_NAME            = var.stage_name
      METRIC_NAMES          = jsonencode(local.metric_names)
      ALARM_NAMES           = jsonencode([for alarm in aws_cloudwatch_metric_alarm.trip : alarm.alarm_name])
      NORMAL_LIMITS         = jsonencode(module.limits.normal)
      CLOSED_LIMITS         = jsonencode(module.limits.closed)
      COOLDOWN_MINUTES      = jsonencode(var.cooldown_minutes)
      REOPEN_GENERATION     = tostring(var.reopen_generation)
      WARNING_PERCENTAGES   = jsonencode(var.warning_percentages)
      MONTHLY_REQUEST_LIMIT = tostring(var.monthly_request_limit)
      PROTECTED_MINUTES     = tostring(var.protected_minutes_per_month)
      STATE_PARAMETER       = aws_ssm_parameter.state.name
      ALARM_TOPIC_ARN       = var.alarm_topic_arn
    }
  }

  depends_on = [aws_cloudwatch_log_group.this, aws_iam_role_policy.this]
}

resource "aws_lambda_function_event_invoke_config" "this" {
  function_name                = aws_lambda_function.this.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 60
}

resource "aws_cloudwatch_event_rule" "tick" {
  name                = local.function_name
  description         = "Runs ${local.function_name} every minute."
  schedule_expression = "rate(1 minute)"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "tick" {
  rule = aws_cloudwatch_event_rule.tick.name
  arn  = aws_lambda_function.this.arn
}

resource "aws_lambda_permission" "tick" {
  statement_id  = "AllowScheduleInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.tick.arn
}
