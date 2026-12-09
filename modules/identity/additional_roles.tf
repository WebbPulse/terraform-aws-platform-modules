resource "aws_iam_role_policy" "additional_role_tables" {
  for_each = var.attach_role_policies && length(local.all_tables) > 0 ? local.additional_roles_by_grant["tables"] : {}

  name   = "identity-${each.key}-tables"
  role   = each.value.role_name
  policy = local.table_policy_json
}

resource "aws_iam_role_policy" "additional_role_signing" {
  for_each = var.attach_role_policies ? local.additional_roles_by_grant["signing"] : {}

  name   = "identity-${each.key}-signing"
  role   = each.value.role_name
  policy = local.signing_policy_json
}

resource "aws_iam_role_policy" "additional_role_mfa" {
  for_each = var.attach_role_policies && local.mfa_key_exists ? local.additional_roles_by_grant["mfa"] : {}

  name   = "identity-${each.key}-mfa"
  role   = each.value.role_name
  policy = local.mfa_policy_json
}

resource "aws_iam_role_policy" "additional_role_users_stream" {
  for_each = var.users_stream_enabled && var.attach_role_policies ? local.users_stream_additional_roles : {}

  name   = "identity-${each.key}-users-stream"
  role   = each.value.role_name
  policy = local.users_stream_policy_json
}
