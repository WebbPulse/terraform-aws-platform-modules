variables {
  name    = "example-test"
  handler = "app.lambda_handler.handler"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "backend/0123abcd.zip"
  }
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
  target = data.aws_lambda_function.api_live
  values = {
    version = "$LATEST"
  }
}

run "snapstart_applies_to_published_versions" {
  command = plan

  variables {
    snapstart = true
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].snap_start[0].apply_on == "PublishedVersions"
    error_message = "snapstart must snapshot published versions."
  }
}

run "warm_ping_off_creates_no_rule" {
  command = plan

  variables {
    warm_ping = false
  }

  assert {
    condition     = length(aws_cloudwatch_event_rule.warm_ping) == 0 && length(aws_lambda_permission.warm_ping) == 0
    error_message = "warm_ping = false must create no rule and no permission."
  }

  assert {
    condition     = output.warm_ping_input == null
    error_message = "warm_ping_input must be null with warm_ping off."
  }
}

run "the_warm_ping_path_and_payload_are_configurable" {
  command = plan

  variables {
    warm_ping_path                = "/_warm"
    warm_ping_schedule_expression = "rate(3 minutes)"
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_target.warm_ping[0].input).requestContext.http.path == "/_warm"
    error_message = "warm_ping_path must reach the generated request."
  }

  assert {
    condition     = aws_cloudwatch_event_rule.warm_ping[0].schedule_expression == "rate(3 minutes)"
    error_message = "warm_ping_schedule_expression must reach the rule."
  }
}

run "a_whole_warm_ping_payload_replaces_the_generated_request" {
  command = plan

  variables {
    warm_ping_payload = "{\"warm\":true}"
  }

  assert {
    condition     = aws_cloudwatch_event_target.warm_ping[0].input == "{\"warm\":true}"
    error_message = "warm_ping_payload must be sent verbatim."
  }
}

run "vpc_config_is_optional_and_reaches_the_function" {
  command = plan

  variables {
    vpc_config = {
      subnet_ids         = ["subnet-0123456789abcdef0"]
      security_group_ids = ["sg-0123456789abcdef0"]
    }
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].vpc_config[0].subnet_ids == toset(["subnet-0123456789abcdef0"])
    error_message = "vpc_config must reach the function."
  }
}

run "environment_and_log_retention_are_passed_in" {
  command = plan

  variables {
    environment_variables = { APP_ENVIRONMENT = "test" }
    log_retention_days    = 30
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].environment[0].variables["APP_ENVIRONMENT"] == "test"
    error_message = "environment_variables must reach the API function."
  }

  assert {
    condition     = aws_cloudwatch_log_group.this["api"].retention_in_days == 30 && aws_cloudwatch_log_group.pruner[0].retention_in_days == 30
    error_message = "log_retention_days must apply to every log group the module creates."
  }
}

run "prune_versions_off_creates_no_pruner" {
  command = plan

  variables {
    prune_versions = false
  }

  assert {
    condition     = length(aws_lambda_function.pruner) == 0 && length(aws_lambda_invocation.prune) == 0 && length(aws_cloudwatch_event_rule.prune) == 0
    error_message = "prune_versions = false must create no pruner, invocation or schedule."
  }
}

run "an_explicit_pruner_name_and_keep_count_are_honoured" {
  command = plan

  variables {
    pruner_function_name = "example-test-custom-prune"
    prune_keep_versions  = 5
  }

  assert {
    condition     = aws_lambda_function.pruner[0].function_name == "example-test-custom-prune" && aws_lambda_function.pruner[0].environment[0].variables["PRUNE_KEEP_VERSIONS"] == "5"
    error_message = "pruner_function_name and prune_keep_versions must reach the pruner."
  }
}

run "an_explicit_function_name_and_ephemeral_storage_are_honoured" {
  command = plan

  variables {
    function_name          = "legacy-api"
    ephemeral_storage_size = 2048
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].function_name == "legacy-api" && aws_lambda_function.ci_managed["api"].ephemeral_storage[0].size == 2048
    error_message = "function_name and ephemeral_storage_size must reach the API function."
  }

  assert {
    condition     = aws_iam_role.this["api"].name == "example-test-api"
    error_message = "The role keeps the <name>-api name when the function is renamed."
  }
}

run "a_fractional_keep_count_is_refused" {
  command = plan

  variables {
    prune_keep_versions = 1.5
  }

  expect_failures = [var.prune_keep_versions]
}
