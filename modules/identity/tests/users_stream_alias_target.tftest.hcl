variables {
  name_prefix        = "example-staging"
  issuer             = "https://api.staging.example.com/api/auth"
  audience           = "example-staging-api"
  registrable_domain = "staging.example.com"

  identity_role_name     = "example-staging-api"
  attach_role_policies   = true
  users_stream_enabled   = true
  users_table_stream_arn = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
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

run "an_unqualified_name_reaches_the_mapping_unchanged" {
  command = plan

  variables {
    identity_function_name = "example-staging-identity"
  }

  assert {
    condition     = aws_lambda_event_source_mapping.users_purge[0].function_name == "example-staging-identity"
    error_message = "With no qualifier the target must be identity_function_name byte for byte, or every existing consumer's mapping shows a diff."
  }

  assert {
    condition     = output.users_stream_function_name == "example-staging-identity"
    error_message = "The target output must echo the string the mapping was given."
  }
}

run "an_alias_arn_reaches_the_mapping_unchanged" {
  command = plan

  variables {
    identity_function_name = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
  }

  assert {
    condition     = aws_lambda_event_source_mapping.users_purge[0].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    error_message = "A qualified alias ARN must reach the mapping as given, so the stream follows the alias across deploys."
  }
}

run "a_name_and_a_qualifier_target_the_alias" {
  command = plan

  variables {
    identity_function_name      = "example-staging-worker"
    identity_function_qualifier = "live"
  }

  assert {
    condition     = aws_lambda_event_source_mapping.users_purge[0].function_name == "example-staging-worker:live"
    error_message = "A qualifier must be appended as name:qualifier, the form CreateEventSourceMapping resolves to the alias."
  }

  assert {
    condition     = output.users_stream_function_name == "example-staging-worker:live"
    error_message = "The target output must carry the qualifier."
  }
}

run "an_unqualified_arn_and_a_qualifier_target_the_alias" {
  command = plan

  variables {
    identity_function_name      = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"
    identity_function_qualifier = "live"
  }

  assert {
    condition     = aws_lambda_event_source_mapping.users_purge[0].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    error_message = "A qualifier on an unqualified ARN must produce the alias ARN."
  }
}

run "a_qualifier_on_a_qualified_arn_is_rejected" {
  command = plan

  variables {
    identity_function_name      = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    identity_function_qualifier = "live"
  }

  expect_failures = [var.identity_function_qualifier]
}

run "a_malformed_qualifier_is_rejected" {
  command = plan

  variables {
    identity_function_name      = "example-staging-worker"
    identity_function_qualifier = "live:1"
  }

  expect_failures = [var.identity_function_qualifier]
}

run "a_qualifier_without_a_function_is_rejected" {
  command = plan

  variables {
    identity_function_qualifier = "live"
  }

  expect_failures = [aws_lambda_event_source_mapping.users_purge]
}

run "pass_through_stays_on_by_default" {
  command = plan

  variables {
    identity_function_name = "example-staging-identity"
  }

  assert {
    condition     = local.identity_environment["AWS_LWA_PASS_THROUGH_PATH"] == "/events"
    error_message = "The pass through flag must default on, or every existing consumer's function loses the adapter route the purge is delivered through."
  }
}

run "pass_through_can_be_turned_off_for_a_worker" {
  command = plan

  variables {
    identity_function_name                = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    users_stream_lwa_pass_through_enabled = false
  }

  assert {
    condition     = !contains(keys(local.identity_environment), "AWS_LWA_PASS_THROUGH_PATH")
    error_message = "With the flag off the adapter variable must be absent, so the API function no longer routes non-HTTP invocations to the purge path."
  }

  assert {
    condition     = local.identity_environment["IDENTITY_EVENTS_PATH"] == "/events"
    error_message = "The flag governs the adapter variable only. The application still reads IDENTITY_EVENTS_PATH."
  }

  assert {
    condition     = local.identity_environment["IDENTITY_USERS_KEY_ATTRIBUTE"] == "id"
    error_message = "The flag governs the adapter variable only. The purge handler still reads IDENTITY_USERS_KEY_ATTRIBUTE."
  }

  assert {
    condition     = length(aws_lambda_event_source_mapping.users_purge) == 1
    error_message = "Turning pass through off must not turn the mapping off."
  }
}

run "pass_through_off_without_a_stream_emits_nothing" {
  command = plan

  variables {
    users_stream_enabled                  = false
    users_stream_lwa_pass_through_enabled = false
  }

  assert {
    condition     = !contains(keys(local.identity_environment), "IDENTITY_EVENTS_PATH")
    error_message = "The flag is read only when the stream is enabled."
  }
}
