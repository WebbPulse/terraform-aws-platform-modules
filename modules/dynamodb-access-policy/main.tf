locals {
  read_write_actions = [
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

  read_only_actions = [
    "dynamodb:BatchGetItem",
    "dynamodb:DescribeTable",
    "dynamodb:GetItem",
    "dynamodb:Query",
    "dynamodb:Scan",
  ]

  stream_actions = [
    "dynamodb:DescribeStream",
    "dynamodb:GetRecords",
    "dynamodb:GetShardIterator",
  ]

  enabled = length(var.access.read_write) + length(var.access.read_only) + length(var.access.streams) > 0

  read_write_tables = distinct(var.access.read_write)

  read_only_tables = [
    for arn in distinct(var.access.read_only) : arn if !contains(local.read_write_tables, arn)
  ]

  stream_tables = distinct(var.access.streams)

  policy_json = local.enabled ? jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      length(local.read_write_tables) == 0 ? [] : [
        {
          Sid      = "ReadWriteOwnTables"
          Effect   = "Allow"
          Action   = local.read_write_actions
          Resource = flatten([for arn in local.read_write_tables : [arn, "${arn}/index/*"]])
        },
      ],
      length(local.read_only_tables) == 0 ? [] : [
        {
          Sid      = "ReadSharedTables"
          Effect   = "Allow"
          Action   = local.read_only_actions
          Resource = flatten([for arn in local.read_only_tables : [arn, "${arn}/index/*"]])
        },
      ],
      length(local.stream_tables) == 0 ? [] : [
        {
          Sid      = "ReadTableStreams"
          Effect   = "Allow"
          Action   = local.stream_actions
          Resource = [for arn in local.stream_tables : "${arn}/stream/*"]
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
