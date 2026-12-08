locals {
  tags = length(var.tags) > 0 ? var.tags : null

  role_name = element(split("/", var.role_arn), length(split("/", var.role_arn)) - 1)

  api_log_group_name = "/aws/lambda/${var.function_name}"

  artifact = {
    s3_bucket         = var.artifact.s3_bucket
    s3_key            = var.artifact.s3_key
    s3_object_version = try(var.artifact.s3_object_version, null) == "" ? null : var.artifact.s3_object_version
    source_code_hash  = try(var.artifact.source_code_hash, null) == "" ? null : var.artifact.source_code_hash
  }

  web_adapter_enabled = var.web_adapter_layer_arn != null

  web_adapter_environment = local.web_adapter_enabled ? {
    AWS_LAMBDA_EXEC_WRAPPER      = "/opt/bootstrap"
    AWS_LWA_PORT                 = tostring(var.web_adapter_port)
    AWS_LWA_READINESS_CHECK_PATH = var.web_adapter_readiness_check_path
  } : {}

  web_adapter_layers = local.web_adapter_enabled ? [var.web_adapter_layer_arn] : []

  api_layers = concat(local.web_adapter_layers, var.layers)

  api_environment_variables = merge(local.web_adapter_environment, var.environment_variables)

  worker_enabled = var.worker != null

  worker = local.worker_enabled ? {
    function_name                  = var.worker.function_name
    handler                        = var.worker.handler
    layers                         = var.worker.web_adapter ? local.api_layers : var.layers
    memory_size                    = var.worker.memory_size
    timeout                        = var.worker.timeout
    environment_variables          = merge(var.worker.web_adapter ? local.web_adapter_environment : {}, var.environment_variables, var.worker.environment_variables)
    role_arn                       = coalesce(var.worker.role_arn, var.role_arn)
    reserved_concurrent_executions = var.worker.reserved_concurrent_executions
    snapstart                      = var.worker.snapstart
    description                    = var.worker.description
    log_group_name                 = "/aws/lambda/${var.worker.function_name}"
  } : null

  pruner_function_name = coalesce(var.pruner_function_name, "${var.function_name}-prune")

  pruner_log_group_name = "/aws/lambda/${local.pruner_function_name}"

  prune_function_names = concat(
    [var.function_name],
    local.worker_enabled ? [local.worker.function_name] : [],
  )

  prune_function_arns = concat(
    [aws_lambda_function.api.arn],
    local.worker_enabled ? [aws_lambda_function.worker[0].arn] : [],
  )

  pruner_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid      = "ReadAliasesAndVersions"
          Effect   = "Allow"
          Action   = ["lambda:ListAliases", "lambda:ListVersionsByFunction"]
          Resource = local.prune_function_arns
        },
        {
          Sid      = "DeleteQualifiedVersionsOnly"
          Effect   = "Allow"
          Action   = ["lambda:DeleteFunction"]
          Resource = [for arn in local.prune_function_arns : "${arn}:*"]
        },
      ],
      var.prune_versions ? [
        {
          Sid      = "WriteOwnLogs"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = "${aws_cloudwatch_log_group.pruner[0].arn}:*"
        },
      ] : [],
    )
  })

  warm_ping_rule_name = "${substr(var.function_name, 0, 54)}-warm-ping"

  warm_ping_event = {
    version        = "2.0"
    routeKey       = "$default"
    rawPath        = var.warm_ping_path
    rawQueryString = ""
    headers = {
      host         = "warm-ping.internal"
      "user-agent" = "lambda-api-warm-ping"
    }
    requestContext = {
      accountId    = "warm-ping"
      apiId        = "warm-ping"
      domainName   = "warm-ping.internal"
      domainPrefix = "warm-ping"
      requestId    = "warm-ping"
      routeKey     = "$default"
      stage        = "$default"
      time         = "01/Jan/1970:00:00:00 +0000"
      timeEpoch    = 0
      http = {
        method    = "GET"
        path      = var.warm_ping_path
        protocol  = "HTTP/1.1"
        sourceIp  = "127.0.0.1"
        userAgent = "lambda-api-warm-ping"
      }
    }
    isBase64Encoded = false
  }

  warm_ping_input = coalesce(var.warm_ping_payload, jsonencode(local.warm_ping_event))
}
