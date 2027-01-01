data "aws_partition" "current" {}

data "aws_region" "current" {}

data "aws_caller_identity" "current" {}

resource "aws_iam_role" "this" {
  for_each = local.roles

  name                 = each.value.name
  permissions_boundary = each.value.permissions_boundary

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "runtime" {
  for_each = local.roles

  name   = "lambda-api-runtime"
  role   = aws_iam_role.this[each.key].id
  policy = local.runtime_policy_json[each.key]
}

resource "aws_iam_role_policy" "inline" {
  for_each = local.role_inline_policies

  name   = each.value.policy_name
  role   = aws_iam_role.this[each.value.role_key].id
  policy = each.value.policy
}

resource "aws_iam_role_policy_attachment" "additional" {
  for_each = local.role_policy_attachments

  role       = aws_iam_role.this[each.value.role_key].name
  policy_arn = each.value.policy_arn
}

module "dynamodb_access_policy" {
  source   = "../dynamodb-access-policy"
  for_each = local.dynamodb_access_roles

  access = each.value
}

resource "aws_iam_policy" "dynamodb_access" {
  for_each = local.dynamodb_access_roles

  name        = "${local.roles[each.key].name}-dynamodb-access"
  description = "DynamoDB table grants of the ${local.roles[each.key].name} Lambda execution role, from ${local.role_inputs[each.key]}.dynamodb_access."
  policy      = local.dynamodb_access_policy_json[each.key]

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(local.dynamodb_access_policy_json[each.key]) <= local.managed_policy_size_limit
      error_message = "${local.role_inputs[each.key]}.dynamodb_access renders a ${length(local.dynamodb_access_policy_json[each.key])}-character policy, over the 6,144 characters IAM allows a managed policy. Split the role's tables, or move some of them into additional_policy_arns."
    }
  }
}

resource "aws_iam_role_policy_attachment" "dynamodb_access" {
  for_each = local.dynamodb_access_roles

  role       = aws_iam_role.this[each.key].name
  policy_arn = aws_iam_policy.dynamodb_access[each.key].arn
}
