locals {
  oidc_provider_url = "https://token.actions.githubusercontent.com"
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.this[0].arn : var.oidc_provider_arn

  repository_subject_prefix = var.repository == null ? null : format(
    "repo:%s@%d/%s@%d",
    var.repository.owner,
    var.repository.owner_id,
    var.repository.name,
    var.repository.id,
  )

  repository_subjects = var.repository == null ? [] : concat(
    [for e in var.repository.environments : "${local.repository_subject_prefix}:environment:${e}"],
    [for b in var.repository.branches : "${local.repository_subject_prefix}:ref:refs/heads/${b}"],
    var.repository.pull_request ? ["${local.repository_subject_prefix}:pull_request"] : [],
  )

  all_subjects = distinct(concat(var.subjects, local.repository_subjects))

  trust_subjects = jsondecode(length(local.all_subjects) == 1 ? jsonencode(local.all_subjects[0]) : jsonencode(local.all_subjects))

  statement_lists = {
    inline  = var.policy_statements
    managed = var.managed_statements
  }

  rendered_statements = {
    for list_name, statements in local.statement_lists : list_name => [
      for s in statements : merge(
        { Effect = s.effect },
        s.actions == null ? {} : { Action = jsondecode(length(s.actions) == 1 ? jsonencode(s.actions[0]) : jsonencode(s.actions)) },
        s.not_actions == null ? {} : { NotAction = jsondecode(length(s.not_actions) == 1 ? jsonencode(s.not_actions[0]) : jsonencode(s.not_actions)) },
        s.resources == null ? {} : { Resource = jsondecode(length(s.resources) == 1 ? jsonencode(s.resources[0]) : jsonencode(s.resources)) },
        s.not_resources == null ? {} : { NotResource = jsondecode(length(s.not_resources) == 1 ? jsonencode(s.not_resources[0]) : jsonencode(s.not_resources)) },
        s.sid == null ? {} : { Sid = s.sid },
        s.condition == null ? {} : {
          Condition = {
            for op, kv in s.condition : op => {
              for k, v in kv : k => jsondecode(length(v) == 1 ? jsonencode(v[0]) : jsonencode(v))
            }
          }
        },
      )
    ]
  }

  policy_statements = local.rendered_statements.inline

  lambda_deploy_actions = [
    "lambda:UpdateFunctionCode",
    "lambda:PublishVersion",
    "lambda:GetFunction",
    "lambda:GetFunctionConfiguration",
    "lambda:GetFunctionCodeSigningConfig",
  ]

  lambda_zip_deploy_actions = [
    "lambda:GetFunction",
    "lambda:GetFunctionConfiguration",
    "lambda:UpdateFunctionCode",
    "lambda:PublishVersion",
    "lambda:GetAlias",
    "lambda:UpdateAlias",
  ]

  ecr_push_actions = [
    "ecr:BatchCheckLayerAvailability",
    "ecr:InitiateLayerUpload",
    "ecr:UploadLayerPart",
    "ecr:CompleteLayerUpload",
    "ecr:PutImage",
    "ecr:BatchGetImage",
    "ecr:DescribeImages",
    "ecr:GetDownloadUrlForLayer",
    "ecr:GetRepositoryPolicy",
  ]

  ecr_pull_actions = [
    "ecr:BatchCheckLayerAvailability",
    "ecr:BatchGetImage",
    "ecr:DescribeImages",
    "ecr:GetDownloadUrlForLayer",
  ]

  spa_sync_actions = [
    "s3:PutObject",
    "s3:GetObject",
    "s3:DeleteObject",
    "s3:ListBucket",
  ]

  codeartifact_read_actions = [
    "codeartifact:DescribePackageVersion",
    "codeartifact:DescribeRepository",
    "codeartifact:GetPackageVersionAsset",
    "codeartifact:GetPackageVersionReadme",
    "codeartifact:GetRepositoryEndpoint",
    "codeartifact:ListPackageVersionAssets",
    "codeartifact:ListPackageVersionDependencies",
    "codeartifact:ListPackageVersions",
    "codeartifact:ListPackages",
    "codeartifact:ReadFromRepository",
  ]

  needs_current_region = anytrue([
    var.codeartifact_read != null && try(var.codeartifact_read.region, null) == null,
    var.lambda_artifact_upload != null && try(var.lambda_artifact_upload.region, null) == null,
  ])

  needs_partition = var.codeartifact_read != null || var.lambda_artifact_upload != null

  needs_caller_account = var.lambda_artifact_upload != null && try(var.lambda_artifact_upload.account_id, null) == null

  lambda_artifact_bucket_name = var.lambda_artifact_upload == null ? null : format(
    "webbpulse-lambda-artifacts-%s-%s",
    coalesce(var.lambda_artifact_upload.account_id, one(data.aws_caller_identity.current[*].account_id)),
    coalesce(var.lambda_artifact_upload.region, one(data.aws_region.current[*].region)),
  )

  lambda_artifact_bucket_arn = var.lambda_artifact_upload == null ? null : "arn:${one(data.aws_partition.current[*].partition)}:s3:::${local.lambda_artifact_bucket_name}"

  codeartifact_arn_prefix = var.codeartifact_read == null ? null : format(
    "arn:%s:codeartifact:%s:%s",
    one(data.aws_partition.current[*].partition),
    coalesce(var.codeartifact_read.region, one(data.aws_region.current[*].region)),
    var.codeartifact_read.domain_owner,
  )

  lambda_invoke_function_arns = var.lambda_image_deploy == null ? [] : (
    var.lambda_image_deploy.invoke_function_arns == null ? var.lambda_image_deploy.function_arns : var.lambda_image_deploy.invoke_function_arns
  )

  lambda_zip_invoke_function_arns = var.lambda_zip_deploy == null ? [] : var.lambda_zip_deploy.invoke_function_arns

  preset_statement_inputs = {
    lambda_image_deploy = concat(
      var.lambda_image_deploy == null ? [] : [
        {
          sid       = "LambdaImageDeploy"
          actions   = tolist(local.lambda_deploy_actions)
          resources = tolist(var.lambda_image_deploy.function_arns)
        },
      ],
      length(local.lambda_invoke_function_arns) == 0 ? [] : [
        {
          sid       = "LambdaSmokeInvoke"
          actions   = tolist(["lambda:InvokeFunction"])
          resources = tolist(local.lambda_invoke_function_arns)
        },
      ],
    )
    lambda_zip_deploy = concat(
      var.lambda_zip_deploy == null ? [] : [
        {
          sid       = "LambdaZipDeploy"
          actions   = tolist(local.lambda_zip_deploy_actions)
          resources = tolist(flatten([for arn in var.lambda_zip_deploy.function_arns : endswith(arn, "*") ? [arn] : [arn, "${arn}:*"]]))
        },
      ],
      length(local.lambda_zip_invoke_function_arns) == 0 ? [] : [
        {
          sid       = "LambdaSmokeInvoke"
          actions   = tolist(["lambda:InvokeFunction"])
          resources = tolist(flatten([for arn in local.lambda_zip_invoke_function_arns : endswith(arn, "*") ? [arn] : [arn, "${arn}:*"]]))
        },
      ],
    )
    lambda_invoke_aliases = length(var.lambda_invoke_aliases) == 0 ? [] : [
      {
        sid       = "LambdaAliasInvoke"
        actions   = tolist(["lambda:InvokeFunction"])
        resources = tolist([for a in var.lambda_invoke_aliases : "${a.function_arn}:${a.alias}"])
      },
    ]
    ecr_push = concat(
      var.ecr_push == null ? [] : [
        {
          sid       = "EcrAuth"
          actions   = tolist(["ecr:GetAuthorizationToken"])
          resources = tolist(["*"])
        },
        {
          sid       = "EcrPush"
          actions   = tolist(local.ecr_push_actions)
          resources = tolist(var.ecr_push.repository_arns)
        },
      ],
      var.ecr_push == null ? [] : length(var.ecr_push.pull_repository_arns) == 0 ? [] : [
        {
          sid       = "EcrPull"
          actions   = tolist(local.ecr_pull_actions)
          resources = tolist(var.ecr_push.pull_repository_arns)
        },
      ],
    )
    codeartifact_read = var.codeartifact_read == null ? [] : [
      {
        sid            = "CodeArtifactToken"
        actions        = tolist(["codeartifact:GetAuthorizationToken"])
        resources      = tolist(["${local.codeartifact_arn_prefix}:domain/${var.codeartifact_read.domain}"])
        condition_json = null
      },
      {
        sid     = "CodeArtifactRead"
        actions = tolist(local.codeartifact_read_actions)
        resources = tolist(concat(
          [for r in var.codeartifact_read.repositories : "${local.codeartifact_arn_prefix}:repository/${var.codeartifact_read.domain}/${r}"],
          [for r in var.codeartifact_read.repositories : "${local.codeartifact_arn_prefix}:package/${var.codeartifact_read.domain}/${r}/*"],
        ))
        condition_json = null
      },
      {
        sid            = "CodeArtifactBearerToken"
        actions        = tolist(["sts:GetServiceBearerToken"])
        resources      = tolist(["*"])
        condition_json = jsonencode({ StringEquals = { "sts:AWSServiceName" = "codeartifact.amazonaws.com" } })
      },
    ]
    lambda_artifact_upload = var.lambda_artifact_upload == null ? [] : [
      {
        sid            = "LambdaArtifactList"
        actions        = tolist(["s3:ListBucket"])
        resources      = tolist([local.lambda_artifact_bucket_arn])
        condition_json = null
      },
      {
        sid            = "LambdaArtifactReadWrite"
        actions        = tolist(["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"])
        resources      = tolist(["${local.lambda_artifact_bucket_arn}/${var.lambda_artifact_upload.prefix}*"])
        condition_json = null
      },
    ]
    spa_deploy = concat(
      var.spa_deploy == null ? [] : [
        {
          sid       = "SpaSync"
          actions   = tolist(local.spa_sync_actions)
          resources = tolist(flatten([for arn in var.spa_deploy.bucket_arns : [arn, "${arn}/*"]]))
        },
      ],
      var.spa_deploy == null ? [] : length(var.spa_deploy.distribution_arns) == 0 ? [] : [
        {
          sid       = "SpaInvalidate"
          actions   = tolist(["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"])
          resources = tolist(var.spa_deploy.distribution_arns)
        },
      ],
    )
  }

  preset_policy_statements = {
    for preset, inputs in local.preset_statement_inputs : preset => [
      for s in inputs : merge(
        {
          Sid      = s.sid
          Effect   = "Allow"
          Action   = jsondecode(length(s.actions) == 1 ? jsonencode(s.actions[0]) : jsonencode(s.actions))
          Resource = jsondecode(length(s.resources) == 1 ? jsonencode(s.resources[0]) : jsonencode(s.resources))
        },
        try(s.condition_json, null) == null ? {} : { Condition = jsondecode(s.condition_json) },
      )
    ] if length(inputs) > 0
  }

  managed_policy_statements = merge(
    local.preset_policy_statements,
    length(var.managed_statements) == 0 ? {} : { managed_statements = local.rendered_statements.managed },
  )

  managed_policy_documents = {
    for key, statements in local.managed_policy_statements : key => jsonencode({
      Version   = "2012-10-17"
      Statement = statements
    })
  }

  inline_policy_document = jsonencode({
    Version   = "2012-10-17"
    Statement = local.policy_statements
  })

  inline_policy_size_limit  = 10240
  managed_policy_size_limit = 6144
  attached_policy_limit     = 10

  attached_policy_count = length(local.managed_policy_documents) + length(var.additional_policy_arns)

  tags = length(var.tags) > 0 ? var.tags : null
}
