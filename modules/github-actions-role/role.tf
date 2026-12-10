resource "aws_iam_role" "this" {
  name                 = var.role_name
  path                 = var.role_path
  description          = var.role_description
  max_session_duration = var.max_session_duration
  permissions_boundary = var.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = local.oidc_provider_arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = var.audience
          }
          StringLike = {
            "token.actions.githubusercontent.com:sub" = local.trust_subjects
          }
        }
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_policy" "this" {
  for_each = local.managed_policy_documents

  name        = "${var.role_name}-${replace(each.key, "_", "-")}"
  path        = var.role_path
  description = each.key == "managed_statements" ? "managed_statements of the ${var.role_name} GitHub Actions role." : "${each.key} preset of the ${var.role_name} GitHub Actions role."
  policy      = each.value

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(each.value) <= local.managed_policy_size_limit
      error_message = "The ${each.key} managed policy renders to ${length(each.value)} characters, over IAM's ${local.managed_policy_size_limit} character managed policy limit. Split the ARNs across fewer statements, or move some statements into policy_statements or a consumer-owned policy passed through additional_policy_arns."
    }
  }
}

resource "aws_iam_role_policy_attachment" "this" {
  for_each = local.managed_policy_documents

  role       = aws_iam_role.this.name
  policy_arn = aws_iam_policy.this[each.key].arn
}

resource "aws_iam_role_policy_attachment" "additional" {
  count = length(var.additional_policy_arns)

  role       = aws_iam_role.this.name
  policy_arn = var.additional_policy_arns[count.index]
}

resource "aws_iam_role_policy" "this" {
  count = length(local.policy_statements) > 0 ? 1 : 0

  name   = var.inline_policy_name
  role   = aws_iam_role.this.id
  policy = local.inline_policy_document

  depends_on = [
    aws_iam_role_policy_attachment.this,
    aws_iam_role_policy_attachment.additional,
  ]

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = length(local.inline_policy_document) <= local.inline_policy_size_limit
      error_message = "The inline policy renders to ${length(local.inline_policy_document)} characters, over IAM's ${local.inline_policy_size_limit} character inline limit. Move statements into managed_statements, or into a consumer-owned policy passed through additional_policy_arns."
    }
  }
}

check "attached_policy_count" {
  assert {
    condition     = local.attached_policy_count <= local.attached_policy_limit
    error_message = "This role would carry ${local.attached_policy_count} managed policies from the module, over IAM's default quota of ${local.attached_policy_limit} per role. The apply fails with LimitExceeded unless the account's quota was raised; fold additional_policy_arns into fewer policies."
  }
}
