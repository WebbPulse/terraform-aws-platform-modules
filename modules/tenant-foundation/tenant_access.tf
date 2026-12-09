data "aws_iam_policy_document" "tenant_access_trust" {
  statement {
    sid     = "AssumeWithOrgSessionTag"
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "AWS"
      identifiers = var.tenant_access_trusted_role_arns
    }

    condition {
      test     = "Null"
      variable = "aws:RequestTag/org_id"
      values   = ["false"]
    }

    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/org_id"
      values   = [local.org_id_pattern]
    }

    condition {
      test     = "ForAllValues:StringEquals"
      variable = "aws:TagKeys"
      values   = ["org_id"]
    }
  }
}

data "aws_iam_policy_document" "tenant_access" {
  dynamic "statement" {
    for_each = length(var.org_scoped_table_arns) > 0 ? [1] : []

    content {
      sid    = "OrgScopedItems"
      effect = "Allow"
      actions = [
        "dynamodb:BatchGetItem",
        "dynamodb:BatchWriteItem",
        "dynamodb:ConditionCheckItem",
        "dynamodb:DeleteItem",
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:Query",
        "dynamodb:UpdateItem",
      ]
      resources = concat(var.org_scoped_table_arns, [for arn in var.org_scoped_table_arns : "${arn}/index/*"])

      condition {
        test     = "ForAllValues:StringLike"
        variable = "dynamodb:LeadingKeys"
        values   = ["${local.principal_org_id}#*"]
      }

      condition {
        test     = "Null"
        variable = "dynamodb:LeadingKeys"
        values   = ["false"]
      }
    }
  }

  dynamic "statement" {
    for_each = length(var.org_bucket_arns) > 0 ? [1] : []

    content {
      sid       = "OrgScopedObjects"
      effect    = "Allow"
      actions   = ["s3:AbortMultipartUpload", "s3:DeleteObject", "s3:GetObject", "s3:PutObject"]
      resources = [for arn in var.org_bucket_arns : "${arn}/orgs/${local.principal_org_id}/*"]
    }
  }

  dynamic "statement" {
    for_each = length(var.org_bucket_arns) > 0 ? [1] : []

    content {
      sid       = "OrgScopedListing"
      effect    = "Allow"
      actions   = ["s3:ListBucket"]
      resources = var.org_bucket_arns

      condition {
        test     = "StringLike"
        variable = "s3:prefix"
        values   = ["orgs/${local.principal_org_id}/*"]
      }
    }
  }

  statement {
    sid       = "OrgKeyCrypto"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey"]
    resources = [local.kms_key_arn_any]

    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:org_id"
      values   = [local.principal_org_id]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.org_id_tag_key}"
      values   = [local.principal_org_id]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.product_tag_key}"
      values   = [var.product]
    }
  }
}

resource "aws_iam_role" "tenant_access" {
  name                 = "${local.name_prefix}-tenant-access"
  description          = "Assumed per request with an org_id session tag; reaches only that org's items, objects and KMS key."
  assume_role_policy   = data.aws_iam_policy_document.tenant_access_trust.json
  max_session_duration = var.tenant_access_max_session_duration
  tags                 = var.tags
}

resource "aws_iam_role_policy" "tenant_access" {
  name   = "org-scoped-access"
  role   = aws_iam_role.tenant_access.id
  policy = data.aws_iam_policy_document.tenant_access.json
}
