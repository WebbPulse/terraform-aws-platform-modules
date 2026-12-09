data "aws_iam_policy_document" "service" {
  statement {
    sid       = "CreateProductOrgKey"
    effect    = "Allow"
    actions   = ["kms:CreateKey"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.product_tag_key}"
      values   = [var.product]
    }

    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/${local.org_id_tag_key}"
      values   = [local.org_id_pattern]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:KeySpec"
      values   = ["SYMMETRIC_DEFAULT"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:KeyUsage"
      values   = ["ENCRYPT_DECRYPT"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:KeyOrigin"
      values   = ["AWS_KMS"]
    }

    condition {
      test     = "Bool"
      variable = "kms:BypassPolicyLockoutSafetyCheck"
      values   = ["false"]
    }
  }

  statement {
    sid       = "TagProductOrgKey"
    effect    = "Allow"
    actions   = ["kms:TagResource"]
    resources = [local.kms_key_arn_any]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/${local.product_tag_key}"
      values   = [var.product]
    }

    condition {
      test     = "StringLike"
      variable = "aws:RequestTag/${local.org_id_tag_key}"
      values   = [local.org_id_pattern]
    }

    condition {
      test     = "StringEqualsIfExists"
      variable = "aws:ResourceTag/${local.product_tag_key}"
      values   = [var.product]
    }

    condition {
      test     = "ForAllValues:StringEquals"
      variable = "aws:TagKeys"
      values   = [local.product_tag_key, local.org_id_tag_key]
    }
  }

  statement {
    sid       = "ManageProductOrgAliasNames"
    effect    = "Allow"
    actions   = ["kms:CreateAlias", "kms:DeleteAlias"]
    resources = [local.kms_alias_arn_glob]
  }

  statement {
    sid       = "ManageProductOrgKeys"
    effect    = "Allow"
    actions   = ["kms:CreateAlias", "kms:DeleteAlias", "kms:DescribeKey", "kms:CancelKeyDeletion", "kms:RotateKeyOnDemand"]
    resources = [local.kms_key_arn_any]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.product_tag_key}"
      values   = [var.product]
    }
  }

  statement {
    sid       = "ShredProductOrgKeys"
    effect    = "Allow"
    actions   = ["kms:ScheduleKeyDeletion"]
    resources = [local.kms_key_arn_any]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/${local.product_tag_key}"
      values   = [var.product]
    }

    condition {
      test     = "NumericEquals"
      variable = "kms:ScheduleKeyDeletionPendingWindowInDays"
      values   = ["30"]
    }
  }

  statement {
    sid       = "ReadStripeWebhookSecret"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.stripe_webhook_secret.arn]
  }
}

resource "aws_iam_policy" "service" {
  name        = "${local.name_prefix}-tenant-service"
  description = "Create, alias, rotate and shred ${var.product} per-org KMS keys under ${local.kms_alias_prefix}, and read the Stripe webhook signing secret."
  policy      = data.aws_iam_policy_document.service.json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "service" {
  count = length(var.service_role_names)

  role       = var.service_role_names[count.index]
  policy_arn = aws_iam_policy.service.arn
}
