locals {
  role_name      = coalesce(var.role_name, "${var.function_name}-role")
  log_group_name = coalesce(var.log_group_name, "/aws/lambda/${var.function_name}")

  any_event_source = length(var.sqs_event_sources) > 0 || length(var.dynamodb_stream_event_sources) > 0

  events_environment = local.any_event_source ? {
    AWS_LWA_PASS_THROUGH_PATH = var.events_path
    APP_EVENTS_PATH           = var.events_path
  } : {}

  environment_variables = merge(var.environment_variables, local.events_environment, var.otel_environment_variables)

  attach_xray_write_policy = var.attach_xray_write_policy && var.tracing_mode == "Active"

  runtime_baseline_enabled = var.enable_log_write || var.enable_xray || length(var.app_secret_arns) > 0 || length(var.kms_key_arns) > 0

  sqs_consume_actions = [
    "sqs:ReceiveMessage",
    "sqs:DeleteMessage",
    "sqs:GetQueueAttributes",
  ]

  sqs_event_source_policy_json = {
    for key, source in var.sqs_event_sources : key => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [
          {
            Sid      = "ConsumeTheQueue"
            Effect   = "Allow"
            Action   = local.sqs_consume_actions
            Resource = [source.queue_arn]
          },
        ],
        source.kms_key_arn == null ? [] : [
          {
            Sid      = "DecryptTheQueuesMessages"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = [source.kms_key_arn]
          },
        ],
      )
    })
  }

  sqs_event_source_regions = {
    for key, source in var.sqs_event_sources : key => split(":", source.queue_arn)[3]
  }

  sqs_event_source_function_targets = {
    for key, source in var.sqs_event_sources : key => (
      source.function_qualifier == null
      ? coalesce(source.function_name, aws_lambda_function.this.arn)
      : "${coalesce(source.function_name, aws_lambda_function.this.arn)}:${source.function_qualifier}"
    )
  }

  sqs_event_source_batching_windows = {
    for key, source in var.sqs_event_sources : key => coalesce(source.maximum_batching_window_seconds, source.maximum_batching_window_in_seconds, 5)
  }

  dynamodb_stream_read_actions = [
    "dynamodb:DescribeStream",
    "dynamodb:GetRecords",
    "dynamodb:GetShardIterator",
    "dynamodb:ListStreams",
  ]

  dynamodb_stream_on_failure_actions = {
    sqs = ["sqs:SendMessage"]
    sns = ["sns:Publish"]
  }

  dynamodb_stream_event_source_policy_json = {
    for key, source in var.dynamodb_stream_event_sources : key => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [
          {
            Sid      = "ReadTheTableStream"
            Effect   = "Allow"
            Action   = local.dynamodb_stream_read_actions
            Resource = [source.stream_arn]
          },
        ],
        source.on_failure_destination_arn == null ? [] : [
          {
            Sid      = "WriteTheDiscardedBatchToTheDestination"
            Effect   = "Allow"
            Action   = local.dynamodb_stream_on_failure_actions[split(":", source.on_failure_destination_arn)[2]]
            Resource = [source.on_failure_destination_arn]
          },
        ],
      )
    })
  }

  dynamodb_stream_event_source_function_targets = {
    for key, source in var.dynamodb_stream_event_sources : key => (
      source.function_qualifier == null
      ? coalesce(source.function_name, aws_lambda_function.this.arn)
      : "${coalesce(source.function_name, aws_lambda_function.this.arn)}:${source.function_qualifier}"
    )
  }

  dynamodb_stream_event_source_regions = {
    for key, source in var.dynamodb_stream_event_sources : key => split(":", source.stream_arn)[3]
  }

  dynamodb_read_write_actions = [
    "dynamodb:BatchGetItem",
    "dynamodb:BatchWriteItem",
    "dynamodb:ConditionCheckItem",
    "dynamodb:DeleteItem",
    "dynamodb:DescribeTable",
    "dynamodb:GetItem",
    "dynamodb:PutItem",
    "dynamodb:Query",
    "dynamodb:Scan",
    "dynamodb:TransactGetItems",
    "dynamodb:TransactWriteItems",
    "dynamodb:UpdateItem",
  ]

  dynamodb_read_only_actions = [
    "dynamodb:BatchGetItem",
    "dynamodb:DescribeTable",
    "dynamodb:GetItem",
    "dynamodb:Query",
    "dynamodb:Scan",
  ]

  dynamodb_table_stream_actions = [
    "dynamodb:DescribeStream",
    "dynamodb:GetRecords",
    "dynamodb:GetShardIterator",
  ]

  dynamodb_access_enabled = length(var.dynamodb_access.read_write) + length(var.dynamodb_access.read_only) + length(var.dynamodb_access.streams) > 0

  dynamodb_read_write_tables = distinct(var.dynamodb_access.read_write)

  dynamodb_read_only_tables = [
    for arn in distinct(var.dynamodb_access.read_only) : arn if !contains(local.dynamodb_read_write_tables, arn)
  ]

  dynamodb_stream_tables = distinct(var.dynamodb_access.streams)

  dynamodb_access_policy_json = local.dynamodb_access_enabled ? jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      length(local.dynamodb_read_write_tables) == 0 ? [] : [
        {
          Sid      = "ReadWriteOwnTables"
          Effect   = "Allow"
          Action   = local.dynamodb_read_write_actions
          Resource = flatten([for arn in local.dynamodb_read_write_tables : [arn, "${arn}/index/*"]])
        },
      ],
      length(local.dynamodb_read_only_tables) == 0 ? [] : [
        {
          Sid      = "ReadSharedTables"
          Effect   = "Allow"
          Action   = local.dynamodb_read_only_actions
          Resource = flatten([for arn in local.dynamodb_read_only_tables : [arn, "${arn}/index/*"]])
        },
      ],
      length(local.dynamodb_stream_tables) == 0 ? [] : [
        {
          Sid      = "ReadTableStreams"
          Effect   = "Allow"
          Action   = local.dynamodb_table_stream_actions
          Resource = [for arn in local.dynamodb_stream_tables : "${arn}/stream/*"]
        },
        {
          Sid      = "ListStreams"
          Effect   = "Allow"
          Action   = ["dynamodb:ListStreams"]
          Resource = ["*"]
        },
      ],
    )
  }) : null
}
