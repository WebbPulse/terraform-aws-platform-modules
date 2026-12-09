variables {
  name_prefix        = "example-staging"
  issuer             = "https://api.staging.example.com/api/auth"
  audience           = "example-staging-api"
  registrable_domain = "staging.example.com"

  identity_role_name   = "example-staging-api"
  attach_role_policies = true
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

run "no_additional_roles_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.additional_role_tables) == 0 && length(aws_iam_role_policy.additional_role_signing) == 0 && length(aws_iam_role_policy.additional_role_mfa) == 0 && length(aws_iam_role_policy.additional_role_users_stream) == 0
    error_message = "An existing consumer that never sets additional_identity_roles must see no new policies."
  }
}

run "the_api_and_worker_roles_get_the_identity_grants" {
  command = plan

  variables {
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api" }
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_tables["api"].role == "example-staging-lambda-api" && aws_iam_role_policy.additional_role_tables["worker"].role == "example-staging-worker"
    error_message = "Each additional role must receive the table grant on its own role."
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_signing["api"].role == "example-staging-lambda-api" && aws_iam_role_policy.additional_role_signing["worker"].role == "example-staging-worker"
    error_message = "Each additional role must receive the signing grant identity_role_name receives."
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_mfa["api"].role == "example-staging-lambda-api" && aws_iam_role_policy.additional_role_mfa["worker"].role == "example-staging-worker"
    error_message = "Each additional role must receive the MFA grant identity_role_name receives when the key exists."
  }

  assert {
    condition     = length(aws_iam_role_policy.additional_role_users_stream) == 0
    error_message = "With the stream off no role gets a stream grant."
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_tables["worker"].name == "identity-worker-tables"
    error_message = "The inline policy name must carry the map key so two roles never share a name."
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_tables) == 1 && aws_iam_role_policy.identity_tables[0].role == "example-staging-api"
    error_message = "Adding roles must not move the existing grants off identity_role_name."
  }
}

run "no_mfa_grant_without_an_mfa_key" {
  command = plan

  variables {
    enable_mfa_encryption_key = false
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.additional_role_mfa) == 0
    error_message = "With no MFA key there is nothing to grant."
  }
}

run "attach_role_policies_off_attaches_nothing_to_additional_roles" {
  command = plan

  variables {
    identity_role_name   = null
    attach_role_policies = false
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.additional_role_tables) == 0 && length(aws_iam_role_policy.additional_role_signing) == 0
    error_message = "attach_role_policies is the module-wide switch and must govern the additional roles too."
  }
}

run "the_users_stream_grant_moves_to_the_worker" {
  command = plan

  variables {
    users_stream_enabled                  = true
    users_table_stream_arn                = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name                = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    users_stream_lwa_pass_through_enabled = false
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api" }
      worker = { role_name = "example-staging-worker", users_stream = true }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.users_stream) == 0
    error_message = "With a worker taking the stream, identity_role_name no longer needs to read it."
  }

  assert {
    condition     = keys(aws_iam_role_policy.additional_role_users_stream) == ["worker"]
    error_message = "Only the entry that sets users_stream may get the stream read grant."
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_users_stream["worker"].role == "example-staging-worker" && jsondecode(aws_iam_role_policy.additional_role_users_stream["worker"].policy).Statement[0].Resource == [var.users_table_stream_arn]
    error_message = "The worker role must get the stream read grant, which CreateEventSourceMapping checks on the target's role."
  }
}

run "the_users_stream_grant_stays_on_the_identity_role_without_a_stream_entry" {
  command = plan

  variables {
    users_stream_enabled   = true
    users_table_stream_arn = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name = "example-staging-identity"
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.users_stream) == 1 && length(aws_iam_role_policy.additional_role_users_stream) == 0
    error_message = "With no entry claiming the stream, the grant must stay where it was."
  }
}

run "two_stream_roles_are_rejected" {
  command = plan

  variables {
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api", users_stream = true }
      worker = { role_name = "example-staging-worker", users_stream = true }
    }
  }

  expect_failures = [var.additional_identity_roles]
}

run "a_key_unfit_for_a_policy_name_is_rejected" {
  command = plan

  variables {
    additional_identity_roles = {
      "the worker" = { role_name = "example-staging-worker" }
    }
  }

  expect_failures = [var.additional_identity_roles]
}

run "a_tables_only_worker_gets_no_signing_or_mfa_grant" {
  command = plan

  variables {
    users_stream_enabled                  = true
    users_table_stream_arn                = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name                = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    users_stream_lwa_pass_through_enabled = false
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api" }
      worker = { role_name = "example-staging-worker", users_stream = true, grants = ["tables"] }
    }
  }

  assert {
    condition     = aws_iam_role_policy.additional_role_tables["worker"].role == "example-staging-worker"
    error_message = "A tables only worker must still get the table grant the purge deletes rows with."
  }

  assert {
    condition     = !contains(keys(aws_iam_role_policy.additional_role_signing), "worker") && !contains(keys(aws_iam_role_policy.additional_role_mfa), "worker")
    error_message = "A worker that asked only for tables must get no signing or MFA policy."
  }

  assert {
    condition     = keys(aws_iam_role_policy.additional_role_users_stream) == ["worker"]
    error_message = "The stream read grant follows users_stream, not grants."
  }

  assert {
    condition     = contains(keys(aws_iam_role_policy.additional_role_signing), "api") && contains(keys(aws_iam_role_policy.additional_role_mfa), "api") && contains(keys(aws_iam_role_policy.additional_role_tables), "api")
    error_message = "An entry that leaves grants unset must still get all three grants."
  }
}

run "the_default_grants_create_all_three_policies" {
  command = plan

  variables {
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = keys(aws_iam_role_policy.additional_role_tables) == ["worker"] && keys(aws_iam_role_policy.additional_role_signing) == ["worker"] && keys(aws_iam_role_policy.additional_role_mfa) == ["worker"]
    error_message = "Leaving grants unset must keep today's behaviour of tables, signing and MFA."
  }
}

run "an_empty_grants_set_leaves_only_the_stream_grant" {
  command = plan

  variables {
    users_stream_enabled   = true
    users_table_stream_arn = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name = "example-staging-worker"
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker", users_stream = true, grants = [] }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.additional_role_tables) == 0 && length(aws_iam_role_policy.additional_role_signing) == 0 && length(aws_iam_role_policy.additional_role_mfa) == 0 && keys(aws_iam_role_policy.additional_role_users_stream) == ["worker"]
    error_message = "An empty grants set must create only the stream grant users_stream asks for."
  }
}

run "an_unknown_grant_name_is_rejected" {
  command = plan

  variables {
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker", grants = ["tables", "stream"] }
    }
  }

  expect_failures = [var.additional_identity_roles]
}

run "the_additional_roles_get_their_grants_without_an_identity_role" {
  command = plan

  variables {
    identity_role_name            = null
    attach_identity_role_policies = false
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api" }
      worker = { role_name = "example-staging-worker", grants = ["tables"] }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_tables) == 0 && length(aws_iam_role_policy.identity_signing) == 0 && length(aws_iam_role_policy.identity_mfa) == 0 && length(aws_iam_role_policy.users_stream) == 0
    error_message = "With attach_identity_role_policies false nothing may be attached to identity_role_name."
  }

  assert {
    condition     = keys(aws_iam_role_policy.additional_role_tables) == ["api", "worker"] && keys(aws_iam_role_policy.additional_role_signing) == ["api"] && keys(aws_iam_role_policy.additional_role_mfa) == ["api"]
    error_message = "The additional roles must keep their grants when there is no legacy identity role."
  }
}

run "the_users_stream_targets_an_additional_role_without_an_identity_role" {
  command = plan

  variables {
    identity_role_name                    = null
    attach_identity_role_policies         = false
    users_stream_enabled                  = true
    users_table_stream_arn                = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name                = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    users_stream_lwa_pass_through_enabled = false
    additional_identity_roles = {
      api    = { role_name = "example-staging-lambda-api" }
      worker = { role_name = "example-staging-worker", users_stream = true, grants = ["tables"] }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.users_stream) == 0 && keys(aws_iam_role_policy.additional_role_users_stream) == ["worker"]
    error_message = "The stream read grant must go to the worker entry and nowhere else."
  }

  assert {
    condition     = length(aws_lambda_event_source_mapping.users_purge) == 1 && aws_lambda_event_source_mapping.users_purge[0].function_name == var.identity_function_name
    error_message = "The purge mapping must still be created, targeting the worker function."
  }
}

run "a_missing_identity_role_is_rejected_while_its_policies_are_on" {
  command = plan

  variables {
    identity_role_name = null
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  expect_failures = [var.identity_role_name]
}

run "a_users_stream_with_no_grantee_is_rejected" {
  command = plan

  variables {
    identity_role_name            = null
    attach_identity_role_policies = false
    users_stream_enabled          = true
    users_table_stream_arn        = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
    identity_function_name        = "example-staging-worker"
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  expect_failures = [var.attach_identity_role_policies]
}

run "attach_identity_role_policies_defaults_to_today" {
  command = plan

  variables {
    additional_identity_roles = {
      worker = { role_name = "example-staging-worker" }
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.identity_tables) == 1 && length(aws_iam_role_policy.identity_signing) == 1 && length(aws_iam_role_policy.identity_mfa) == 1
    error_message = "Leaving attach_identity_role_policies unset must keep every identity_role_name policy, so existing consumers plan no change."
  }
}
