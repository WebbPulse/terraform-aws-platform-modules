locals {
  tags = length(var.tags) > 0 ? var.tags : null

  ci_managed = var.code_delivery == "ci"

  api_function_name = coalesce(var.function_name, "${var.name}-api")

  artifact = {
    s3_bucket         = var.artifact.s3_bucket
    s3_key            = var.artifact.s3_key
    s3_object_version = try(var.artifact.s3_object_version, null) == "" ? null : var.artifact.s3_object_version
    source_code_hash  = try(var.artifact.source_code_hash, null) == "" ? null : var.artifact.source_code_hash
  }

  deploy_artifact_s3_prefix = trimsuffix(coalesce(var.deploy_artifact_s3_prefix, try(regex("^(.*)/[^/]*$", var.artifact.s3_key)[0], "")), "/")

  web_adapter_enabled = var.web_adapter_layer_arn != null

  web_adapter_environment = local.web_adapter_enabled ? {
    AWS_LAMBDA_EXEC_WRAPPER      = "/opt/bootstrap"
    AWS_LWA_PORT                 = tostring(var.web_adapter_port)
    AWS_LWA_READINESS_CHECK_PATH = var.web_adapter_readiness_check_path
  } : {}

  web_adapter_layers = local.web_adapter_enabled ? [var.web_adapter_layer_arn] : []

  functions = merge(
    {
      api = {
        function_name                  = local.api_function_name
        role_key                       = "api"
        handler                        = var.handler
        description                    = var.description
        layers                         = concat(local.web_adapter_layers, var.layers)
        memory_size                    = var.memory_size
        timeout                        = var.timeout
        ephemeral_storage_size         = var.ephemeral_storage_size
        environment_variables          = merge(local.web_adapter_environment, var.environment_variables)
        reserved_concurrent_executions = var.reserved_concurrent_executions
        snapstart                      = var.snapstart
        extra_aliases                  = []
      }
    },
    {
      for k, w in var.workers : k => {
        function_name                  = coalesce(w.function_name, "${var.name}-${k}")
        role_key                       = w.role == null ? "worker" : "worker-${k}"
        handler                        = w.handler
        description                    = w.description
        layers                         = concat(w.web_adapter ? local.web_adapter_layers : [], var.layers)
        memory_size                    = w.memory_size
        timeout                        = w.timeout
        ephemeral_storage_size         = w.ephemeral_storage_size
        environment_variables          = merge(w.web_adapter ? local.web_adapter_environment : {}, w.inherit_api_environment ? var.environment_variables : {}, w.environment_variables)
        reserved_concurrent_executions = w.reserved_concurrent_executions
        snapstart                      = w.snapstart
        extra_aliases                  = w.extra_aliases
      }
    },
  )

  placeholder_bootstrap = local.ci_managed && var.bootstrap_package == "placeholder"

  bootstrap = local.placeholder_bootstrap ? {
    s3_bucket         = null
    s3_key            = null
    s3_object_version = null
    filename          = one(module.placeholder[*].output_path)
    source_code_hash  = one(module.placeholder[*].output_base64sha256)
    } : {
    s3_bucket         = local.artifact.s3_bucket
    s3_key            = local.artifact.s3_key
    s3_object_version = local.artifact.s3_object_version
    filename          = null
    source_code_hash  = local.artifact.source_code_hash
  }

  api_live_fields = {
    memory_size       = jsonencode(local.functions.api.memory_size)
    timeout           = jsonencode(local.functions.api.timeout)
    runtime           = jsonencode(var.runtime)
    handler           = jsonencode(local.functions.api.handler)
    architectures     = jsonencode(var.architectures)
    layers            = jsonencode(local.functions.api.layers)
    ephemeral_storage = jsonencode([{ size = local.functions.api.ephemeral_storage_size }])
    environment       = jsonencode(length(local.functions.api.environment_variables) > 0 ? [{ variables = local.functions.api.environment_variables }] : [])
  }

  aliases = merge([
    for k, f in local.functions : {
      for a in concat([var.alias_name], f.extra_aliases) : "${k}/${a}" => {
        function_key = k
        name         = a
      }
    }
  ]...)

  function_resources = merge(aws_lambda_function.ci_managed, aws_lambda_function.terraform_managed)

  alias_resources = merge(aws_lambda_alias.ci_managed, aws_lambda_alias.terraform_managed)

  api_function = local.function_resources["api"]

  api_alias = local.alias_resources["api/${var.alias_name}"]

  roles = merge(
    {
      api = merge(var.api_role, { name = coalesce(var.api_role.name, "${var.name}-api") })
    },
    length(var.workers) > 0 ? {
      worker = merge(var.worker_role, { name = coalesce(var.worker_role.name, "${var.name}-worker") })
    } : {},
    {
      for k, w in var.workers : "worker-${k}" => merge(w.role, { name = coalesce(w.role.name, "${var.name}-worker-${k}") })
      if w.role != null
    },
  )

  role_inputs = merge(
    { api = "api_role", worker = "worker_role" },
    { for k, w in var.workers : "worker-${k}" => "workers.${k}.role" if w.role != null },
  )

  role_log_function_keys = {
    for role_key, role in local.roles : role_key => [
      for k, f in local.functions : k if f.role_key == role_key || (role_key == "worker" && k != "api")
    ]
  }

  role_policy_attachments = merge([
    for role_key, role in local.roles : {
      for policy_key, arn in role.additional_policy_arns : "${role_key}/${policy_key}" => {
        role_key   = role_key
        policy_arn = arn
      }
    }
  ]...)

  role_inline_policies = merge([
    for role_key, role in local.roles : {
      for policy_name, json in role.inline_policies : "${role_key}/${policy_name}" => {
        role_key    = role_key
        policy_name = policy_name
        policy      = json
      }
    }
  ]...)

  runtime_policy_json = {
    for role_key, role in local.roles : role_key => jsonencode({
      Version = "2012-10-17"
      Statement = concat(
        [
          {
            Sid      = "WriteOwnLogs"
            Effect   = "Allow"
            Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
            Resource = [for k in local.role_log_function_keys[role_key] : "${aws_cloudwatch_log_group.this[k].arn}:*"]
          },
        ],
        var.tracing_mode == null ? [] : [
          {
            Sid      = "WriteTraces"
            Effect   = "Allow"
            Action   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
            Resource = "*"
          },
        ],
        var.vpc_config == null ? [] : [
          {
            Sid    = "ManageVpcNetworkInterfaces"
            Effect = "Allow"
            Action = [
              "ec2:CreateNetworkInterface",
              "ec2:DescribeNetworkInterfaces",
              "ec2:DescribeSubnets",
              "ec2:DeleteNetworkInterface",
              "ec2:AssignPrivateIpAddresses",
              "ec2:UnassignPrivateIpAddresses",
            ]
            Resource = "*"
          },
        ],
        length(role.secret_arns) == 0 ? [] : [
          {
            Sid      = "ReadSecrets"
            Effect   = "Allow"
            Action   = ["secretsmanager:GetSecretValue"]
            Resource = role.secret_arns
          },
        ],
        length(role.kms_key_arns) == 0 || role.kms_via_services != null ? [] : [
          {
            Sid      = "DecryptWithKeys"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = role.kms_key_arns
          },
        ],
        length(role.kms_key_arns) == 0 || role.kms_via_services == null ? [] : [
          {
            Sid      = "DecryptWithKeys"
            Effect   = "Allow"
            Action   = ["kms:Decrypt"]
            Resource = role.kms_key_arns
            Condition = {
              StringEquals = {
                "kms:ViaService" = [for service in coalesce(role.kms_via_services, []) : "${service}.${data.aws_region.current.region}.amazonaws.com"]
              }
            }
          },
        ],
      )
    })
  }

  managed_policy_size_limit = 6144

  dynamodb_access_roles = {
    for role_key, role in local.roles : role_key => role.dynamodb_access
    if length(role.dynamodb_access.read_write) + length(role.dynamodb_access.read_only) + length(role.dynamodb_access.streams) > 0
  }

  dynamodb_access_policy_json = {
    for role_key, policy in module.dynamodb_access_policy : role_key => policy.json
  }

  pruner_function_name = coalesce(var.pruner_function_name, "${var.name}-prune")

  pruner_log_group_name = "/aws/lambda/${local.pruner_function_name}"

  prune_function_names = [for k, f in local.functions : f.function_name]

  prune_function_arns = [for k, f in local.function_resources : f.arn]

  prune_input = jsonencode({
    function_names = local.prune_function_names
    keep_versions  = var.prune_keep_versions
  })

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

  settings_publisher_function_name = coalesce(var.settings_publisher_function_name, "${var.name}-settings")

  settings_publisher_log_group_name = "/aws/lambda/${local.settings_publisher_function_name}"

  settings_publisher_grants = [
    {
      Sid      = "PublishVersions"
      Effect   = "Allow"
      Action   = ["lambda:GetFunctionConfiguration", "lambda:PublishVersion"]
      Resource = flatten([for arn in local.deploy_function_arns : [arn, "${arn}:*"]])
    },
    {
      Sid      = "MoveAliases"
      Effect   = "Allow"
      Action   = ["lambda:GetAlias", "lambda:UpdateAlias"]
      Resource = concat(local.deploy_function_arns, flatten([for name, aliases in local.deploy_targets : [for a in aliases : "${local.deploy_function_arn_prefix}${name}:${a}"]]))
    },
    {
      Sid      = "CheckApiVersionHealth"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = ["${local.deploy_function_arn_prefix}${local.api_function_name}:*"]
    },
  ]

  versioned_settings = {
    for k, f in local.functions : k => {
      architectures          = var.architectures
      environment_variables  = f.environment_variables
      ephemeral_storage_size = f.ephemeral_storage_size
      handler                = f.handler
      layers                 = f.layers
      logging                = [var.log_format, var.application_log_level, var.system_log_level]
      memory_size            = f.memory_size
      role                   = aws_iam_role.this[f.role_key].arn
      runtime                = var.runtime
      snapstart              = f.snapstart
      timeout                = f.timeout
      tracing_mode           = var.tracing_mode
      vpc_config             = var.vpc_config
    }
  }

  artifact_partition = data.aws_partition.current.partition

  deploy_function_arn_prefix = "arn:${data.aws_partition.current.partition}:lambda:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:function:"

  deploy_function_arns = [for k, f in local.functions : "${local.deploy_function_arn_prefix}${f.function_name}"]

  deploy_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid    = "PublishCode"
          Effect = "Allow"
          Action = [
            "lambda:UpdateFunctionCode",
            "lambda:PublishVersion",
            "lambda:GetFunction",
            "lambda:GetFunctionConfiguration",
          ]
          Resource = flatten([for arn in local.deploy_function_arns : [arn, "${arn}:*"]])
        },
        {
          Sid      = "MoveAliases"
          Effect   = "Allow"
          Action   = ["lambda:GetAlias", "lambda:UpdateAlias"]
          Resource = concat(local.deploy_function_arns, flatten([for name, aliases in local.deploy_targets : [for a in aliases : "${local.deploy_function_arn_prefix}${name}:${a}"]]))
        },
        {
          Sid      = "ReadArtifacts"
          Effect   = "Allow"
          Action   = ["s3:GetObject", "s3:GetObjectVersion"]
          Resource = "arn:${local.artifact_partition}:s3:::${local.artifact.s3_bucket}/${local.deploy_artifact_s3_prefix == "" ? "" : "${local.deploy_artifact_s3_prefix}/"}*"
        },
      ],
      local.canary_deploy_statements,
    )
  })

  canary_application_name       = local.api_function_name
  canary_deployment_config_name = "${local.api_function_name}-${var.canary_steps.type}-${var.canary_steps.percentage}pct-${var.canary_steps.interval_minutes}min"
  canary_role_name              = "${var.name}-canary"
  canary_error_alarm_name       = "${local.api_function_name}-${var.alias_name}-canary-errors"
  canary_latency_alarm_name     = "${local.api_function_name}-${var.alias_name}-canary-p99"

  canary_alarm_dimensions = {
    FunctionName = local.api_function_name
    Resource     = "${local.api_function_name}:${var.alias_name}"
  }

  canary_alarm_names = concat(
    [local.canary_error_alarm_name],
    var.canary_alarm_thresholds.p99_alarm ? [local.canary_latency_alarm_name] : [],
    var.canary_alarm_names,
  )

  canary_arn_prefix = "arn:${data.aws_partition.current.partition}:codedeploy:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:"

  canary_deploy_statements = var.canary_enabled ? [
    {
      Sid    = "RunCanaryDeployments"
      Effect = "Allow"
      Action = [
        "codedeploy:CreateDeployment",
        "codedeploy:GetDeployment",
        "codedeploy:StopDeployment",
        "codedeploy:GetDeploymentConfig",
        "codedeploy:RegisterApplicationRevision",
        "codedeploy:GetApplicationRevision",
      ]
      Resource = [
        "${local.canary_arn_prefix}application:${local.canary_application_name}",
        "${local.canary_arn_prefix}deploymentgroup:${local.canary_application_name}/${var.alias_name}",
        "${local.canary_arn_prefix}deploymentconfig:${local.canary_deployment_config_name}",
      ]
    },
  ] : []

  deploy_targets = {
    for k, f in local.functions : f.function_name => concat([var.alias_name], f.extra_aliases)
  }

  warm_ping_rule_name = "${var.name}-warm-ping"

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
