resource "aws_kms_key" "pooled" {
  description = "Pooled tenant key for ${local.name_prefix}. Wraps one KEK per org, stored as <org_id>#KEK in ${local.key_store_table_name} under encryption context org_id and product; deleting an org's KEK items crypto-shreds that org."

  key_usage                = "ENCRYPT_DECRYPT"
  customer_master_key_spec = "SYMMETRIC_DEFAULT"
  enable_key_rotation      = false
  deletion_window_in_days  = 30

  policy = data.aws_iam_policy_document.pooled_key.json

  tags = var.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "pooled" {
  name          = local.pooled_key_alias
  target_key_id = aws_kms_key.pooled.key_id
}

data "aws_iam_policy_document" "pooled_key" {
  statement {
    sid    = "EnableIAMPoliciesInThisAccount"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }
}

resource "aws_dynamodb_table" "key_store" {
  name         = local.key_store_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  point_in_time_recovery {
    enabled                 = true
    recovery_period_in_days = 7
  }

  deletion_protection_enabled = true

  tags = merge(var.tags, { "webbpulse:backup" = "never" })
}

locals {
  key_service_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "WrapAndUnwrapOrgKeks"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKeyWithoutPlaintext"]
        Resource = aws_kms_key.pooled.arn
        Condition = {
          StringEquals = { "kms:EncryptionContext:product" = var.product }
          Null         = { "kms:EncryptionContext:org_id" = "false" }
        }
      },
      {
        Sid      = "RotatePooledKeyOnDemand"
        Effect   = "Allow"
        Action   = ["kms:RotateKeyOnDemand"]
        Resource = aws_kms_key.pooled.arn
      },
      {
        Sid      = "ReadWriteKeyStore"
        Effect   = "Allow"
        Action   = ["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query"]
        Resource = local.key_store_table_arn
      },
    ]
  })
}

resource "aws_iam_policy" "key_service" {
  name        = "${local.name_prefix}-tenant-keys"
  description = "Create, unwrap and shred ${local.name_prefix} org KEKs under the pooled tenant key, and rotate that key on demand."
  policy      = local.key_service_policy_json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "key_service" {
  count = length(var.key_service_role_names)

  role       = var.key_service_role_names[count.index]
  policy_arn = aws_iam_policy.key_service.arn
}
