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

run "no_role_is_created_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role.tenant_access) == 0 && length(aws_iam_role_policy.tenant_access) == 0
    error_message = "The tenant-access role must be opt-in, so existing consumers plan no change."
  }

  assert {
    condition     = output.tenant_access_role_arn == null && output.tenant_access_role_name == null
    error_message = "The role outputs must be null without a role."
  }
}

run "the_module_declares_one_key_and_one_table" {
  command = plan

  assert {
    condition     = length(flatten([for f in fileset(path.module, "*.tf") : regexall("resource \"aws_kms_key\"", file("${path.module}/${f}"))])) == 1 && aws_kms_key.pooled.key_usage == "ENCRYPT_DECRYPT"
    error_message = "The module must declare exactly one KMS key, without count or for_each."
  }

  assert {
    condition     = length(flatten([for f in fileset(path.module, "*.tf") : regexall("resource \"aws_dynamodb_table\"", file("${path.module}/${f}"))])) == 1 && aws_dynamodb_table.key_store.hash_key == "pk"
    error_message = "The module must declare exactly one table, the key store, without count or for_each."
  }
}

run "every_grant_is_fenced_by_the_org_session_tag" {
  command = plan

  variables {
    tenant_access_role = {
      trusted_role_names = ["flag-staging-api", "flag-staging-github-actions-deploy"]
      table_arns         = ["arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-flags"]
      buckets = {
        snapshots = { bucket_arn = "arn:aws:s3:::flag-staging-snapshots", org_prefix = "snapshots/v1/" }
        exports   = { bucket_arn = "arn:aws:s3:::flag-staging-exports", pooled_key_encrypted = true }
      }
    }
  }

  assert {
    condition     = aws_iam_role.tenant_access[0].name == "flag-staging-tenant-access" && jsonencode(jsondecode(aws_iam_role_policy.tenant_access[0].policy)) == jsonencode(jsondecode(local.tenant_access_policy_json))
    error_message = "The role must be <product>-<environment>-tenant-access and carry the fenced policy."
  }

  assert {
    condition = jsondecode(aws_iam_role.tenant_access[0].assume_role_policy).Statement == [{
      Sid       = "AssumeTaggedWithOneOrg"
      Effect    = "Allow"
      Principal = { AWS = ["arn:aws:iam::123456789012:role/flag-staging-api", "arn:aws:iam::123456789012:role/flag-staging-github-actions-deploy"] }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringLike                  = { "aws:RequestTag/org_id" = "??????????????????????????" }
        "ForAllValues:StringEquals" = { "aws:TagKeys" = ["org_id"] }
      }
    }]
    error_message = "Only the named roles may assume the role, and only with a 26 character org_id tag and no other."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(local.tenant_access_policy_json).Statement :
      s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"] == ["$${aws:PrincipalTag/org_id}#*"] && s.Condition.Null["dynamodb:LeadingKeys"] == "false"
      if startswith(s.Action[0], "dynamodb:")
    ])
    error_message = "Every DynamoDB statement must be fenced by LeadingKeys, and refuse a call that carries none."
  }

  assert {
    condition = [
      for s in jsondecode(local.tenant_access_policy_json).Statement : s.Action
      if contains(s.Resource, "arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-tenant-keys")
    ] == [["dynamodb:GetItem", "dynamodb:Query"]]
    error_message = "The key store must be read only."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(local.tenant_access_policy_json).Statement : s.Resource if contains(s.Action, "dynamodb:PutItem")
    ])) == toset(["arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-flags", "arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-flags/index/*"])
    error_message = "Item writes must cover only the listed tables and their indexes."
  }

  assert {
    condition     = !anytrue([for s in jsondecode(local.tenant_access_policy_json).Statement : length(setintersection(s.Action, ["dynamodb:Scan", "dynamodb:PartiQLSelect", "dynamodb:*", "s3:*"])) > 0])
    error_message = "No action that LeadingKeys or a prefix cannot fence may be granted."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(local.tenant_access_policy_json).Statement : s.Resource if contains(s.Action, "s3:GetObject")
      ])) == toset([
      "arn:aws:s3:::flag-staging-snapshots/snapshots/v1/$${aws:PrincipalTag/org_id}/*",
      "arn:aws:s3:::flag-staging-exports/orgs/$${aws:PrincipalTag/org_id}/*",
    ])
    error_message = "Objects must be fenced by each bucket's own org prefix, orgs/ by default."
  }

  assert {
    condition = {
      for s in jsondecode(local.tenant_access_policy_json).Statement : s.Resource[0] => s.Condition.StringLike["s3:prefix"] if contains(s.Action, "s3:ListBucket")
      } == {
      "arn:aws:s3:::flag-staging-snapshots" = ["snapshots/v1/$${aws:PrincipalTag/org_id}/*"]
      "arn:aws:s3:::flag-staging-exports"   = ["orgs/$${aws:PrincipalTag/org_id}/*"]
    }
    error_message = "Listing must be fenced by the same org prefix as the objects."
  }

  assert {
    condition = [
      for s in jsondecode(local.tenant_access_policy_json).Statement : { action = s.Action, resource = s.Resource, condition = s.Condition } if startswith(s.Action[0], "kms:")
      ] == [
      {
        action   = ["kms:Decrypt"]
        resource = ["arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"]
        condition = { StringEquals = {
          "kms:EncryptionContext:org_id"  = "$${aws:PrincipalTag/org_id}"
          "kms:EncryptionContext:product" = "flag"
        } }
      },
      {
        action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        resource = ["arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"]
        condition = { StringEquals = {
          "kms:ViaService"                   = "s3.us-west-2.amazonaws.com"
          "kms:EncryptionContext:aws:s3:arn" = ["arn:aws:s3:::flag-staging-exports"]
        } }
      },
    ]
    error_message = "KMS must be Decrypt under the caller's org and this product, plus S3's own use of the key for pooled-key buckets only."
  }

  assert {
    condition = length(setintersection(
      flatten([for doc in [local.key_service_policy_json, local.tenant_access_policy_json] : [for s in jsondecode(doc).Statement : s.Action]]),
      ["kms:*", "kms:CreateKey", "kms:CreateAlias", "kms:UpdateAlias", "kms:DeleteAlias", "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion"],
    )) == 0
    error_message = "No policy may grant key creation, alias or deletion actions."
  }
}

run "read_only_drops_every_write" {
  command = plan

  variables {
    tenant_access_role = {
      trusted_role_names = ["flag-staging-api"]
      table_arns         = ["arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-flags"]
      buckets            = { exports = { bucket_arn = "arn:aws:s3:::flag-staging-exports", pooled_key_encrypted = true } }
      read_only          = true
    }
  }

  assert {
    condition = toset(flatten([for s in jsondecode(local.tenant_access_policy_json).Statement : s.Action])) == toset([
      "dynamodb:BatchGetItem", "dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:Query", "kms:Decrypt", "s3:GetObject", "s3:ListBucket",
    ])
    error_message = "A read-only role must hold no write action."
  }
}

run "the_smallest_role_reaches_only_its_own_kek" {
  command = plan

  variables {
    tenant_access_role = { trusted_role_names = ["flag-staging-api"] }
  }

  assert {
    condition     = [for s in jsondecode(local.tenant_access_policy_json).Statement : s.Sid] == ["ReadOwnKeks", "UnwrapOwnKeks"]
    error_message = "Without tables or buckets the role must hold only the key-store read and the unwrap."
  }
}

run "a_role_nobody_can_assume_is_rejected" {
  command = plan

  variables {
    tenant_access_role = { trusted_role_names = [] }
  }

  expect_failures = [var.tenant_access_role]
}

run "a_trusted_role_arn_is_rejected" {
  command = plan

  variables {
    tenant_access_role = { trusted_role_names = ["arn:aws:iam::123456789012:root"] }
  }

  expect_failures = [var.tenant_access_role]
}

run "a_wildcard_table_is_rejected" {
  command = plan

  variables {
    tenant_access_role = {
      trusted_role_names = ["flag-staging-api"]
      table_arns         = ["arn:aws:dynamodb:us-west-2:123456789012:table/flag-*"]
    }
  }

  expect_failures = [var.tenant_access_role]
}

run "listing_the_key_store_is_rejected" {
  command = plan

  variables {
    tenant_access_role = {
      trusted_role_names = ["flag-staging-api"]
      table_arns         = ["arn:aws:dynamodb:us-west-2:123456789012:table/flag-staging-tenant-keys"]
    }
  }

  expect_failures = [var.tenant_access_role]
}

run "a_prefix_without_a_trailing_slash_is_rejected" {
  command = plan

  variables {
    tenant_access_role = {
      trusted_role_names = ["flag-staging-api"]
      buckets            = { snapshots = { bucket_arn = "arn:aws:s3:::flag-staging-snapshots", org_prefix = "snapshots/v1" } }
    }
  }

  expect_failures = [var.tenant_access_role]
}
