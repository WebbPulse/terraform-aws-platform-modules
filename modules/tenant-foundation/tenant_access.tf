locals {
  tenant_access_enabled   = var.tenant_access_role != null
  tenant_access_read_only = try(var.tenant_access_role.read_only, true)
  tenant_access_tables    = try(var.tenant_access_role.table_arns, [])
  tenant_access_buckets   = try(var.tenant_access_role.buckets, {})

  tenant_access_pooled_key_bucket_arns = [for bucket in local.tenant_access_buckets : bucket.bucket_arn if bucket.pooled_key_encrypted]

  org_principal_tag   = "$${aws:PrincipalTag/org_id}"
  org_id_like_pattern = join("", [for _ in range(26) : "?"])

  org_leading_keys_condition = {
    "ForAllValues:StringLike" = { "dynamodb:LeadingKeys" = ["${local.org_principal_tag}#*"] }
    Null                      = { "dynamodb:LeadingKeys" = "false" }
  }

  tenant_access_trust_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AssumeTaggedWithOneOrg"
        Effect = "Allow"
        Principal = {
          AWS = [for name in try(var.tenant_access_role.trusted_role_names, []) : "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:role/${name}"]
        }
        Action = ["sts:AssumeRole", "sts:TagSession"]
        Condition = {
          StringLike                  = { "aws:RequestTag/org_id" = local.org_id_like_pattern }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["org_id"] }
        }
      },
    ]
  })

  tenant_access_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid       = "ReadOwnKeks"
          Effect    = "Allow"
          Action    = ["dynamodb:GetItem", "dynamodb:Query"]
          Resource  = [local.key_store_table_arn]
          Condition = local.org_leading_keys_condition
        },
        {
          Sid      = "UnwrapOwnKeks"
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = [aws_kms_key.pooled.arn]
          Condition = {
            StringEquals = {
              "kms:EncryptionContext:org_id"  = local.org_principal_tag
              "kms:EncryptionContext:product" = var.product
            }
          }
        },
      ],
      length(local.tenant_access_tables) == 0 ? [] : [
        {
          Sid    = "UseOwnItems"
          Effect = "Allow"
          Action = concat(
            ["dynamodb:BatchGetItem", "dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:Query"],
            local.tenant_access_read_only ? [] : ["dynamodb:BatchWriteItem", "dynamodb:DeleteItem", "dynamodb:PutItem", "dynamodb:UpdateItem"],
          )
          Resource  = flatten([for arn in local.tenant_access_tables : [arn, "${arn}/index/*"]])
          Condition = local.org_leading_keys_condition
        },
      ],
      [
        for key, bucket in local.tenant_access_buckets : {
          Effect = "Allow"
          Action = concat(
            ["s3:GetObject"],
            local.tenant_access_read_only ? [] : ["s3:DeleteObject", "s3:PutObject"],
          )
          Resource = ["${bucket.bucket_arn}/${bucket.org_prefix}${local.org_principal_tag}/*"]
        }
      ],
      [
        for key, bucket in local.tenant_access_buckets : {
          Effect   = "Allow"
          Action   = ["s3:ListBucket"]
          Resource = [bucket.bucket_arn]
          Condition = {
            StringLike = { "s3:prefix" = ["${bucket.org_prefix}${local.org_principal_tag}/*"] }
          }
        }
      ],
      length(local.tenant_access_pooled_key_bucket_arns) == 0 ? [] : [
        {
          Sid      = "UsePooledKeyThroughS3"
          Effect   = "Allow"
          Action   = concat(["kms:Decrypt"], local.tenant_access_read_only ? [] : ["kms:GenerateDataKey"])
          Resource = [aws_kms_key.pooled.arn]
          Condition = {
            StringEquals = {
              "kms:ViaService"                   = "s3.${data.aws_region.current.region}.amazonaws.com"
              "kms:EncryptionContext:aws:s3:arn" = local.tenant_access_pooled_key_bucket_arns
            }
          }
        },
      ],
    )
  })
}

resource "aws_iam_role" "tenant_access" {
  count = local.tenant_access_enabled ? 1 : 0

  name                 = "${local.name_prefix}-tenant-access"
  description          = "Reaches one ${local.name_prefix} org's data. Assumed with the session tag org_id, which every grant is fenced by."
  assume_role_policy   = local.tenant_access_trust_policy_json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy" "tenant_access" {
  count = local.tenant_access_enabled ? 1 : 0

  name   = "own-org-only"
  role   = aws_iam_role.tenant_access[0].id
  policy = local.tenant_access_policy_json
}
