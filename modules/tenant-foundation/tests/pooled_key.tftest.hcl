variables {
  product     = "flag"
  environment = "staging"
}

provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_data {
  target = data.aws_partition.current
  values = {
    partition = "aws"
  }
}

override_data {
  target = data.aws_region.current
  values = {
    region = "us-west-2"
  }
}

override_resource {
  target          = aws_kms_key.pooled
  override_during = plan
  values = {
    arn    = "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"
    key_id = "11111111-2222-3333-4444-555555555555"
  }
}

run "there_is_exactly_one_pooled_symmetric_key_with_rotation_off" {
  command = plan

  assert {
    condition     = aws_kms_key.pooled.key_usage == "ENCRYPT_DECRYPT" && aws_kms_key.pooled.customer_master_key_spec == "SYMMETRIC_DEFAULT"
    error_message = "The pooled key must be a symmetric encrypt/decrypt key."
  }

  assert {
    condition     = aws_kms_key.pooled.enable_key_rotation == false
    error_message = "Automatic rotation must be off (Tyler, 2026-12-09)."
  }

  assert {
    condition     = aws_kms_key.pooled.deletion_window_in_days == 30
    error_message = "The pooled key deletion window must be 30 days."
  }

  assert {
    condition     = aws_kms_alias.pooled.name == "alias/flag-staging/tenant"
    error_message = "The pooled key alias must be alias/<product>-<environment>/tenant."
  }
}

run "the_key_store_has_seven_day_pitr_deletion_protection_and_no_backup" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.key_store.name == "flag-staging-tenant-keys" && aws_dynamodb_table.key_store.hash_key == "pk" && aws_dynamodb_table.key_store.range_key == "sk"
    error_message = "The key store must be <product>-<environment>-tenant-keys keyed on pk and sk."
  }

  assert {
    condition     = aws_dynamodb_table.key_store.billing_mode == "PAY_PER_REQUEST"
    error_message = "The key store must be on-demand so it costs nothing at rest."
  }

  assert {
    condition     = aws_dynamodb_table.key_store.point_in_time_recovery[0].enabled && aws_dynamodb_table.key_store.point_in_time_recovery[0].recovery_period_in_days == 7
    error_message = "The key store must have PITR with a 7-day recovery period."
  }

  assert {
    condition     = aws_dynamodb_table.key_store.deletion_protection_enabled
    error_message = "Deletion protection must be on."
  }

  assert {
    condition     = aws_dynamodb_table.key_store.tags["webbpulse:backup"] == "never"
    error_message = "The key store must be tagged out of AWS Backup selections."
  }
}

run "service_roles_get_wrap_unwrap_rotate_and_item_access_only" {
  command = plan

  variables {
    key_service_role_names = ["flag-staging-api", "flag-staging-worker"]
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.key_service) == 2 && aws_iam_role_policy_attachment.key_service[1].role == "flag-staging-worker"
    error_message = "The key-service policy must attach to every key_service_role_names role, by position."
  }

  assert {
    condition     = alltrue([for s in jsondecode(local.key_service_policy_json).Statement : s.Resource == "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555" if startswith(s.Action[0], "kms:")])
    error_message = "Every KMS statement must be scoped to the pooled key ARN."
  }

  assert {
    condition     = toset(jsondecode(local.key_service_policy_json).Statement[0].Action) == toset(["kms:Decrypt", "kms:GenerateDataKeyWithoutPlaintext"])
    error_message = "Wrap and unwrap must be GenerateDataKeyWithoutPlaintext and Decrypt only."
  }

  assert {
    condition     = jsondecode(local.key_service_policy_json).Statement[0].Condition.StringEquals["kms:EncryptionContext:product"] == "flag"
    error_message = "Wrap and unwrap must be bound to this product's encryption context."
  }

  assert {
    condition     = jsondecode(local.key_service_policy_json).Statement[1].Action == ["kms:RotateKeyOnDemand"]
    error_message = "The only key-management action must be RotateKeyOnDemand."
  }

  assert {
    condition     = alltrue([for s in jsondecode(local.key_service_policy_json).Statement : alltrue([for a in s.Action : !contains(["kms:CreateKey", "kms:CreateAlias", "kms:DeleteAlias", "kms:UpdateAlias", "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion", "kms:*"], a)])])
    error_message = "No key creation, alias or deletion action may be granted."
  }

  assert {
    condition     = jsondecode(local.key_service_policy_json).Statement[2].Resource == "arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-tenant-keys"
    error_message = "Key-store access must be scoped to the key-store table."
  }

  assert {
    condition     = toset(jsondecode(local.key_service_policy_json).Statement[2].Action) == toset(["dynamodb:DeleteItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query"])
    error_message = "Key-store access must be PutItem, GetItem, Query and DeleteItem."
  }
}

run "a_key_service_role_arn_is_rejected" {
  command = plan

  variables {
    key_service_role_names = ["arn:aws:iam::123456789012:role/flag-staging-api"]
  }

  expect_failures = [var.key_service_role_names]
}
