resource "aws_iam_role_policy_attachment" "this" {
  for_each = var.policy_arns

  role       = local.role_name
  policy_arn = each.value
}

resource "aws_cloudwatch_log_group" "api" {
  name              = local.api_log_group_name
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "api" {
  function_name = var.function_name
  description   = var.description
  role          = var.role_arn
  package_type  = "Zip"
  runtime       = var.runtime
  handler       = var.handler
  architectures = var.architectures
  memory_size   = var.memory_size
  timeout       = var.timeout
  layers        = local.api_layers
  publish       = true

  reserved_concurrent_executions = var.reserved_concurrent_executions

  s3_bucket         = local.artifact.s3_bucket
  s3_key            = local.artifact.s3_key
  s3_object_version = local.artifact.s3_object_version
  source_code_hash  = local.artifact.source_code_hash

  dynamic "environment" {
    for_each = length(local.api_environment_variables) > 0 ? [1] : []

    content {
      variables = local.api_environment_variables
    }
  }

  dynamic "tracing_config" {
    for_each = var.tracing_mode == null ? [] : [var.tracing_mode]

    content {
      mode = tracing_config.value
    }
  }

  logging_config {
    log_format            = var.log_format
    application_log_level = var.application_log_level
    system_log_level      = var.system_log_level
  }

  dynamic "vpc_config" {
    for_each = var.vpc_config == null ? [] : [var.vpc_config]

    content {
      subnet_ids         = vpc_config.value.subnet_ids
      security_group_ids = vpc_config.value.security_group_ids
    }
  }

  dynamic "snap_start" {
    for_each = var.snapstart ? [1] : []

    content {
      apply_on = "PublishedVersions"
    }
  }

  tags = local.tags

  depends_on = [
    aws_cloudwatch_log_group.api,
    aws_iam_role_policy_attachment.this,
  ]
}

resource "aws_lambda_alias" "api" {
  name             = var.alias_name
  function_name    = aws_lambda_function.api.function_name
  function_version = aws_lambda_function.api.version
}
