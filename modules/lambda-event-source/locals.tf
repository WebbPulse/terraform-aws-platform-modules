locals {
  function_target = var.function_qualifier == null ? var.function_name : "${var.function_name}:${var.function_qualifier}"

  function_qualifiers = {
    for key, source in var.event_sources : key => source.function_qualifier == null ? var.function_qualifier : source.function_qualifier
  }

  function_targets = {
    for key, source in var.event_sources : key => (
      local.function_qualifiers[key] == null
      ? coalesce(source.function_name, var.function_name)
      : "${coalesce(source.function_name, var.function_name)}:${local.function_qualifiers[key]}"
    )
  }

  source_types = {
    for key, source in var.event_sources : key => split(":", source.source_arn)[2]
  }

  source_read_actions = {
    sqs = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
    ]
    dynamodb = [
      "dynamodb:DescribeStream",
      "dynamodb:GetRecords",
      "dynamodb:GetShardIterator",
      "dynamodb:ListStreams",
    ]
    kinesis = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:ListShards",
    ]
  }

  destination_send_actions = {
    sqs = ["sqs:SendMessage"]
    sns = ["sns:Publish"]
  }

  is_stream = {
    for key, type in local.source_types : key => type != "sqs"
  }

  event_sources = {
    for key, source in var.event_sources : key => merge(source, {
      batch_size                     = coalesce(source.batch_size, local.is_stream[key] ? 100 : 10)
      starting_position              = local.is_stream[key] ? coalesce(source.starting_position, "LATEST") : null
      bisect_batch_on_function_error = local.is_stream[key] ? coalesce(source.bisect_batch_on_function_error, true) : null
      maximum_retry_attempts         = local.is_stream[key] ? coalesce(source.maximum_retry_attempts, 10) : null
    })
  }

  policy_json = {
    for key, source in var.event_sources : key => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [
          {
            Sid      = "ReadTheEventSource"
            Effect   = "Allow"
            Action   = local.source_read_actions[local.source_types[key]]
            Resource = [source.source_arn]
          },
        ],
        source.kms_key_arn == null ? [] : [
          {
            Sid      = "DecryptTheEventSource"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = [source.kms_key_arn]
          },
        ],
        source.on_failure_destination_arn == null ? [] : [
          {
            Sid      = "SendDiscardedBatchesToTheDestination"
            Effect   = "Allow"
            Action   = local.destination_send_actions[split(":", source.on_failure_destination_arn)[2]]
            Resource = [source.on_failure_destination_arn]
          },
        ],
      )
    })
  }
}
