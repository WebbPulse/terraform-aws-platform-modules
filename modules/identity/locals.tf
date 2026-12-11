locals {
  signing_key_name  = "${var.name_prefix}-identity-signing"
  signing_key_alias = "alias/${local.signing_key_name}"
  mfa_key_name      = "${var.name_prefix}-identity-mfa"
  mfa_key_alias     = "alias/${local.mfa_key_name}"
  authorizer_name   = coalesce(var.authorizer_name, "${var.name_prefix}-identity-jwt")

  tags = length(var.tags) > 0 ? var.tags : null

  signing_key_tags = merge(
    var.name_tag ? { Name = local.signing_key_name } : {},
    var.tags,
  )

  mfa_key_tags = merge(
    var.name_tag ? { Name = local.mfa_key_name } : {},
    var.tags,
  )

  mfa_key_exists = var.enable_mfa_encryption_key || var.mfa_encryption_key_arn != null

  mfa_key_arn = var.enable_mfa_encryption_key ? one(aws_kms_key.identity_mfa[*].arn) : var.mfa_encryption_key_arn

  mfa_key_actions = ["kms:GenerateDataKey", "kms:Decrypt"]

  mfa_provider_token_purpose = "oauth-provider-token"

  mfa_encryption_context_purposes = var.mfa_encryption_context_purpose == null ? [] : distinct([var.mfa_encryption_context_purpose, local.mfa_provider_token_purpose])

  generated_mfa_key_policy = one(data.aws_iam_policy_document.mfa_key[*].json)

  mfa_policy_statement = merge(
    {
      Sid      = "SealAndOpenTotpSeeds"
      Effect   = "Allow"
      Action   = local.mfa_key_actions
      Resource = [local.mfa_key_arn]
    },
    var.mfa_encryption_context_purpose == null ? {} : {
      Condition = {
        StringEquals = {
          "kms:EncryptionContext:purpose" = local.mfa_encryption_context_purposes
        }
      }
    },
  )

  mfa_policy_json = jsonencode({
    Version   = "2012-10-17"
    Statement = [local.mfa_policy_statement]
  })

  oauth_server_tables = var.oauth_server_enabled ? var.oauth_server_tables : {}

  api_keys_tables = var.api_keys_table_enabled ? { (var.api_keys_table_key) = var.api_keys_table } : {}

  share_tokens_tables = var.share_tokens_table_enabled ? { (var.share_tokens_table_key) = var.share_tokens_table } : {}

  device_grant_tables = var.device_grant_enabled ? var.device_grant_tables : {}

  optional_tables = merge(local.oauth_server_tables, local.api_keys_tables, local.share_tokens_tables, local.device_grant_tables)

  all_tables = merge(var.tables, local.optional_tables)

  table_names = {
    for key, table in local.all_tables : key => "${var.name_prefix}-${key}"
  }

  table_tags = {
    for key, table in local.all_tables : key => merge(
      var.name_tag ? { Name = local.table_names[key] } : {},
      var.tags,
      table.tags,
    )
  }

  signing_key_indexes = range(var.signing_key_count)

  signing_key_order = concat(
    [var.active_signing_key],
    [for i in local.signing_key_indexes : i if i != var.active_signing_key],
  )

  signing_key_arns = [for i in local.signing_key_order : aws_kms_key.identity_signing[i].arn]

  active_signing_key_arn = aws_kms_key.identity_signing[var.active_signing_key].arn

  signing_actions = ["kms:Sign", "kms:GetPublicKey"]

  generated_signing_key_policy = data.aws_iam_policy_document.signing_key.json

  signing_key_arns_sorted = sort([for k in aws_kms_key.identity_signing : k.arn])

  signing_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "SignAccessTokensAndPublishTheJwks"
        Effect   = "Allow"
        Action   = local.signing_actions
        Resource = local.signing_key_arns_sorted
      },
    ]
  })

  table_arns_list = [for key in sort(keys(aws_dynamodb_table.this)) : aws_dynamodb_table.this[key].arn]

  table_policy_resources = concat(
    local.table_arns_list,
    [for arn in local.table_arns_list : "${arn}/index/*"],
  )

  table_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "IdentityTableAccess"
        Effect   = "Allow"
        Action   = var.table_policy_actions
        Resource = local.table_policy_resources
      },
    ]
  })

  additional_grant_resources = {
    for name, grant in var.additional_table_grants : name => flatten([
      for table in sort(grant.tables) : [
        aws_dynamodb_table.this[table].arn,
        "${aws_dynamodb_table.this[table].arn}/index/*",
      ]
    ])
  }

  additional_grant_policy_json = {
    for name, grant in var.additional_table_grants : name => jsonencode({
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "IdentityTableAccess"
          Effect   = "Allow"
          Action   = coalesce(grant.actions, var.table_policy_actions)
          Resource = local.additional_grant_resources[name]
        },
      ]
    })
  }

  oauth_server_table_names = {
    for key in sort(keys(local.oauth_server_tables)) : key => local.table_names[key]
  }

  api_keys_table_name = var.api_keys_table_enabled ? local.table_names[var.api_keys_table_key] : null

  consent_user_index_name = try(
    one([
      for index in local.oauth_server_tables["oauth-consents"].global_secondary_indexes :
      index.name if index.hash_key == "user_id"
    ]),
    null,
  )

  api_keys_user_index_name = try(
    one([
      for index in local.api_keys_tables[var.api_keys_table_key].global_secondary_indexes :
      index.name if index.hash_key == "user_id"
    ]),
    null,
  )

  api_keys_tenant_index_name = try(
    one([
      for index in local.api_keys_tables[var.api_keys_table_key].global_secondary_indexes :
      index.name if index.hash_key == "tenant_id"
    ]),
    null,
  )

  share_tokens_table_name = var.share_tokens_table_enabled ? local.table_names[var.share_tokens_table_key] : null

  share_tokens_tenant_index_name = try(
    one([
      for index in local.share_tokens_tables[var.share_tokens_table_key].global_secondary_indexes :
      index.name if index.hash_key == "tenant_id" && index.range_key == "created_at"
    ]),
    null,
  )

  share_tokens_target_index_name = try(
    one([
      for index in local.share_tokens_tables[var.share_tokens_table_key].global_secondary_indexes :
      index.name if index.hash_key == "tenant_id" && index.range_key == "target_key"
    ]),
    null,
  )

  device_grant_table_names = {
    for key in sort(keys(local.device_grant_tables)) : key => local.table_names[key]
  }

  device_code_user_code_index_name = try(
    one([
      for index in local.device_grant_tables["device-codes"].global_secondary_indexes :
      index.name if index.hash_key == "user_code_hash"
    ]),
    null,
  )

  device_grant_user_index_name = try(
    one([
      for index in local.device_grant_tables["device-grants"].global_secondary_indexes :
      index.name if index.hash_key == "user_id"
    ]),
    null,
  )

  oauth_server_environment = var.oauth_server_enabled && var.oauth_server_mcp_resource_url != null ? {
    IDENTITY_MCP_OAUTH_ENABLED = "true"
    IDENTITY_MCP_RESOURCE_URL  = var.oauth_server_mcp_resource_url
  } : {}

  mfa_environment = local.mfa_key_exists ? {
    IDENTITY_DATA_KEY_ARN = local.mfa_key_arn
  } : {}

  refresh_user_index_name = try(
    one([
      for index in var.tables["refresh-tokens"].global_secondary_indexes :
      index.name if index.hash_key == "user_id"
    ]),
    null,
  )

  refresh_user_index_environment = local.refresh_user_index_name == null ? {} : {
    IDENTITY_REFRESH_USER_INDEX = local.refresh_user_index_name
  }

  users_stream_environment = var.users_stream_enabled ? merge(
    var.users_stream_lwa_pass_through_enabled ? {
      AWS_LWA_PASS_THROUGH_PATH = var.users_stream_events_path
    } : {},
    {
      IDENTITY_EVENTS_PATH         = var.users_stream_events_path
      IDENTITY_USERS_KEY_ATTRIBUTE = var.users_key_attribute
    },
  ) : {}

  users_stream_function_name = var.identity_function_qualifier == null || var.identity_function_name == null ? var.identity_function_name : "${var.identity_function_name}:${var.identity_function_qualifier}"

  attach_identity_role_policies = var.attach_role_policies && var.attach_identity_role_policies

  additional_identity_role_grants = ["tables", "signing", "mfa"]

  additional_roles_by_grant = {
    for grant in local.additional_identity_role_grants : grant => {
      for key, role in var.additional_identity_roles : key => role if contains(role.grants, grant)
    }
  }

  users_stream_additional_roles = {
    for key, role in var.additional_identity_roles : key => role if role.users_stream
  }

  users_stream_on_identity_role = length(local.users_stream_additional_roles) == 0

  users_stream_policy_actions = [
    "dynamodb:DescribeStream",
    "dynamodb:GetRecords",
    "dynamodb:GetShardIterator",
    "dynamodb:ListStreams",
  ]

  users_stream_policy_json = var.users_stream_enabled ? jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadTheUsersTableStream"
        Effect   = "Allow"
        Action   = local.users_stream_policy_actions
        Resource = [var.users_table_stream_arn]
      },
    ]
  }) : null

  identity_environment = merge(
    {
      IDENTITY_ISSUER           = var.issuer
      IDENTITY_AUDIENCE         = var.audience
      IDENTITY_SIGNING_KEY_ARNS = jsonencode(local.signing_key_arns)
      IDENTITY_COOKIE_DOMAIN    = var.registrable_domain
      IDENTITY_RP_ID            = var.registrable_domain
    },
    local.refresh_user_index_environment,
    local.mfa_environment,
    local.users_stream_environment,
    local.oauth_server_environment,
  )
}
