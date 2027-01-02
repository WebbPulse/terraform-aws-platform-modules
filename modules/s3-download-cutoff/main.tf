data "aws_partition" "current" {}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

locals {
  partition       = data.aws_partition.current.partition
  account_id      = data.aws_caller_identity.current.account_id
  region          = data.aws_region.current.region
  function_name   = "${var.name}-s3-download-cutoff"
  bucket_arn      = "arn:${local.partition}:s3:::${var.bucket_name}"
  probe_key       = ".s3-download-cutoff/probe"
  logs_bucket     = "${var.name}-dl-cutoff-${local.account_id}"
  logs_bucket_arn = "arn:${local.partition}:s3:::${local.logs_bucket}"
  logs_prefix     = "AWSLogs/${local.account_id}/CloudTrail/${local.region}/"
  tally_key       = "tally.json"
  trail_arn       = "arn:${local.partition}:cloudtrail:${local.region}:${local.account_id}:trail/${local.function_name}"
  role_names      = [for arn in var.reader_role_arns : reverse(split("/", arn))[0]]
}

resource "aws_s3_bucket" "logs" {
  bucket        = local.logs_bucket
  force_destroy = true
  tags          = var.tags
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "expire-logs"
    status = "Enabled"

    filter {
      prefix = "AWSLogs/"
    }

    expiration {
      days = var.log_retention_days
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "TrailChecksTheBucket"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = local.logs_bucket_arn
        Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn } }
      },
      {
        Sid       = "TrailWritesLogs"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${local.logs_bucket_arn}/AWSLogs/${local.account_id}/*"
        Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn, "s3:x-amz-acl" = "bucket-owner-full-control" } }
      },
      {
        Sid       = "OnlyOverTls"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [local.logs_bucket_arn, "${local.logs_bucket_arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.logs]
}

resource "aws_cloudtrail" "downloads" {
  name           = local.function_name
  s3_bucket_name = aws_s3_bucket.logs.id

  enable_logging                = true
  is_multi_region_trail         = false
  include_global_service_events = false
  enable_log_file_validation    = false

  advanced_event_selector {
    name = "Downloads from ${var.bucket_name}"

    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }

    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"]
    }

    field_selector {
      field       = "resources.ARN"
      starts_with = ["${local.bucket_arn}/"]
    }

    field_selector {
      field  = "eventSource"
      equals = ["s3.amazonaws.com"]
    }

    field_selector {
      field  = "eventName"
      equals = ["GetObject"]
    }

    field_selector {
      field = "userIdentity.arn"
      starts_with = [
        for role in concat(local.role_names, [local.function_name]) :
        "arn:${local.partition}:sts::${local.account_id}:assumed-role/${role}/"
      ]
    }
  }

  tags = var.tags

  lifecycle {
    ignore_changes = [enable_logging]
  }

  depends_on = [aws_s3_bucket_policy.logs]
}

resource "aws_s3_object" "probe" {
  bucket       = var.bucket_name
  key          = local.probe_key
  content      = join("", [for _ in range(1024) : "."])
  content_type = "text/plain"
}

resource "aws_iam_policy" "deny_signed_downloads" {
  name        = "${local.function_name}-deny"
  description = "Refuses downloads through signed links from ${var.bucket_name}. ${local.function_name} attaches it while downloads are paused."
  tags        = var.tags

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenySignedDownloads"
      Effect    = "Deny"
      Action    = ["s3:GetObject", "s3:GetObjectVersion"]
      Resource  = "${local.bucket_arn}/*"
      Condition = { StringEquals = { "s3:authType" = "REST-QUERY-STRING" } }
    }]
  })
}

resource "aws_ssm_parameter" "state" {
  name           = "/${var.name}/s3-download-cutoff/state"
  description    = "State of ${local.function_name}. The function writes it. To reopen downloads, raise reopen_generation instead of editing it."
  type           = "String"
  insecure_value = jsonencode({ tripped = false, generation = var.reopen_generation })
  tags           = var.tags

  lifecycle {
    ignore_changes = [insecure_value]
  }
}

data "archive_file" "cutoff" {
  type        = "zip"
  source_file = "${path.module}/lambda/cutoff/cutoff.py"
  output_path = "${path.module}/.build/cutoff.zip"
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = 30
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
  name = "s3-download-cutoff"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ChangeOnlyTheBlock"
        Effect    = "Allow"
        Action    = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
        Resource  = var.reader_role_arns
        Condition = { ArnEquals = { "iam:PolicyARN" = aws_iam_policy.deny_signed_downloads.arn } }
      },
      {
        Sid      = "SeeWhereTheBlockIs"
        Effect   = "Allow"
        Action   = ["iam:ListEntitiesForPolicy"]
        Resource = aws_iam_policy.deny_signed_downloads.arn
      },
      {
        Sid      = "StartAndStopOwnTrail"
        Effect   = "Allow"
        Action   = ["cloudtrail:GetTrailStatus", "cloudtrail:StartLogging", "cloudtrail:StopLogging"]
        Resource = local.trail_arn
      },
      {
        Sid      = "ListLogs"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = local.logs_bucket_arn
      },
      {
        Sid      = "ReadLogs"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${local.logs_bucket_arn}/AWSLogs/*"
      },
      {
        Sid      = "KeepTally"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${local.logs_bucket_arn}/${local.tally_key}"
      },
      {
        Sid      = "ReadTestObject"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${local.bucket_arn}/${local.probe_key}"
      },
      {
        Sid      = "KeepOwnState"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:PutParameter"]
        Resource = aws_ssm_parameter.state.arn
      },
      {
        Sid      = "SendAlerts"
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = var.alarm_topic_arn
      },
      {
        Sid      = "WriteOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.this.arn}:*"
      },
    ]
  })
}

resource "aws_lambda_function" "this" {
  function_name = local.function_name
  description   = "Pauses signed downloads from ${var.bucket_name} when a limit is passed."
  role          = aws_iam_role.this.arn

  filename         = data.archive_file.cutoff.output_path
  source_code_hash = data.archive_file.cutoff.output_base64sha256
  handler          = "cutoff.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  memory_size      = 1024
  timeout          = 240
  tags             = var.tags

  reserved_concurrent_executions = 1

  environment {
    variables = {
      CUTOFF_NAME       = local.function_name
      BUCKET            = var.bucket_name
      LOGS_BUCKET       = aws_s3_bucket.logs.id
      LOGS_PREFIX       = local.logs_prefix
      TALLY_KEY         = local.tally_key
      TRAIL_ARN         = local.trail_arn
      PROBE_KEY         = aws_s3_object.probe.key
      ROLE_NAMES        = jsonencode(local.role_names)
      DENY_POLICY_ARN   = aws_iam_policy.deny_signed_downloads.arn
      LIMITS            = jsonencode(var.limits)
      REOPEN_GENERATION = tostring(var.reopen_generation)
      STATE_PARAMETER   = aws_ssm_parameter.state.name
      ALARM_TOPIC_ARN   = var.alarm_topic_arn
    }
  }

  depends_on = [aws_cloudwatch_log_group.this, aws_iam_role_policy.this]
}

resource "aws_lambda_function_event_invoke_config" "this" {
  function_name                = aws_lambda_function.this.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 300
}

resource "aws_cloudwatch_event_rule" "tick" {
  name                = local.function_name
  description         = "Runs ${local.function_name} every five minutes, besides each new log file."
  schedule_expression = "rate(5 minutes)"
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

resource "aws_lambda_permission" "logs" {
  statement_id   = "AllowLogBucketInvoke"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.this.function_name
  principal      = "s3.amazonaws.com"
  source_arn     = local.logs_bucket_arn
  source_account = local.account_id
}

resource "aws_s3_bucket_notification" "logs" {
  bucket = aws_s3_bucket.logs.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.this.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = local.logs_prefix
    filter_suffix       = ".json.gz"
  }

  depends_on = [aws_lambda_permission.logs]
}

resource "aws_cloudwatch_metric_alarm" "failing" {
  alarm_name          = "${local.function_name}-failing"
  alarm_description   = "${local.function_name} failed or has not run for 10 minutes, so downloads may not be limited, a pause may be incomplete or refused reads may still be billed. Read its log group, then check its schedule rule."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.this.function_name }
  statistic           = "Sum"
  period              = 600
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
  tags                = var.tags
}
