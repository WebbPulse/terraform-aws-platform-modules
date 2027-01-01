resource "aws_cloudwatch_log_group" "this" {
  for_each = local.functions

  name              = "/aws/lambda/${each.value.function_name}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "ci_managed" {
  for_each = local.ci_managed ? local.functions : {}

  function_name = each.value.function_name
  description   = each.value.description
  role          = aws_iam_role.this[each.value.role_key].arn
  package_type  = "Zip"
  runtime       = var.runtime
  handler       = each.value.handler
  architectures = var.architectures
  memory_size   = each.value.memory_size
  timeout       = each.value.timeout
  layers        = each.value.layers
  publish       = false

  reserved_concurrent_executions = each.value.reserved_concurrent_executions

  s3_bucket         = local.bootstrap.s3_bucket
  s3_key            = local.bootstrap.s3_key
  s3_object_version = local.bootstrap.s3_object_version
  filename          = local.bootstrap.filename
  source_code_hash  = local.bootstrap.source_code_hash

  ephemeral_storage {
    size = each.value.ephemeral_storage_size
  }

  dynamic "environment" {
    for_each = length(each.value.environment_variables) > 0 ? [1] : []

    content {
      variables = each.value.environment_variables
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
    for_each = each.value.snapstart ? [1] : []

    content {
      apply_on = "PublishedVersions"
    }
  }

  tags = local.tags

  lifecycle {
    ignore_changes = [s3_bucket, s3_key, s3_object_version, filename, source_code_hash]

    precondition {
      condition     = length(jsonencode(each.value.environment_variables)) <= 4096
      error_message = "The environment of ${each.value.function_name} is ${length(jsonencode(each.value.environment_variables))} bytes as JSON, over the 4096 Lambda accepts. Move values to Secrets Manager, SSM or the package."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.this,
    aws_iam_role_policy.runtime,
    aws_iam_role_policy.inline,
    aws_iam_role_policy_attachment.additional,
    aws_iam_role_policy_attachment.dynamodb_access,
  ]
}

resource "aws_lambda_function" "terraform_managed" {
  for_each = local.ci_managed ? {} : local.functions

  function_name = each.value.function_name
  description   = each.value.description
  role          = aws_iam_role.this[each.value.role_key].arn
  package_type  = "Zip"
  runtime       = var.runtime
  handler       = each.value.handler
  architectures = var.architectures
  memory_size   = each.value.memory_size
  timeout       = each.value.timeout
  layers        = each.value.layers
  publish       = true

  reserved_concurrent_executions = each.value.reserved_concurrent_executions

  s3_bucket         = local.artifact.s3_bucket
  s3_key            = local.artifact.s3_key
  s3_object_version = local.artifact.s3_object_version
  source_code_hash  = local.artifact.source_code_hash

  ephemeral_storage {
    size = each.value.ephemeral_storage_size
  }

  dynamic "environment" {
    for_each = length(each.value.environment_variables) > 0 ? [1] : []

    content {
      variables = each.value.environment_variables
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
    for_each = each.value.snapstart ? [1] : []

    content {
      apply_on = "PublishedVersions"
    }
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(jsonencode(each.value.environment_variables)) <= 4096
      error_message = "The environment of ${each.value.function_name} is ${length(jsonencode(each.value.environment_variables))} bytes as JSON, over the 4096 Lambda accepts. Move values to Secrets Manager, SSM or the package."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.this,
    aws_iam_role_policy.runtime,
    aws_iam_role_policy.inline,
    aws_iam_role_policy_attachment.additional,
    aws_iam_role_policy_attachment.dynamodb_access,
  ]
}

data "aws_lambda_function" "ci_managed_published" {
  for_each = aws_lambda_function.ci_managed

  function_name = each.value.function_name

  depends_on = [aws_lambda_function.ci_managed]
}

resource "aws_lambda_alias" "ci_managed" {
  for_each = local.ci_managed ? local.aliases : {}

  name             = each.value.name
  function_name    = aws_lambda_function.ci_managed[each.value.function_key].function_name
  function_version = data.aws_lambda_function.ci_managed_published[each.value.function_key].version

  lifecycle {
    ignore_changes = [function_version, routing_config]
  }
}

resource "aws_lambda_alias" "terraform_managed" {
  for_each = local.ci_managed ? {} : local.aliases

  name             = each.value.name
  function_name    = aws_lambda_function.terraform_managed[each.value.function_key].function_name
  function_version = aws_lambda_function.terraform_managed[each.value.function_key].version
}
