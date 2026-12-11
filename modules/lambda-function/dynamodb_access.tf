module "dynamodb_access_policy" {
  source = "../dynamodb-access-policy"

  access = var.dynamodb_access
}

resource "aws_iam_role_policy" "dynamodb_access" {
  count = local.dynamodb_access_enabled ? 1 : 0

  name   = var.dynamodb_access_policy_name
  role   = aws_iam_role.this.id
  policy = local.dynamodb_access_policy_json
}
