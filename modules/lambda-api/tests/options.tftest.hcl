variables {
  function_name = "example-test-api"
  role_arn      = "arn:aws:iam::123456789012:role/service/example-test-api"
  handler       = "app.lambda_handler.handler"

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

run "snapstart_applies_to_published_versions" {
  command = plan

  variables {
    snapstart = true
  }

  assert {
    condition     = aws_lambda_function.api.snap_start[0].apply_on == "PublishedVersions"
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
    condition     = aws_lambda_function.api.vpc_config[0].subnet_ids == toset(["subnet-0123456789abcdef0"])
    error_message = "vpc_config must reach the function."
  }
}

run "policy_arns_attach_to_the_role_named_by_role_arn" {
  command = plan

  variables {
    policy_arns = {
      vpc = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
    }
  }

  assert {
    condition     = aws_iam_role_policy_attachment.this["vpc"].role == "example-test-api"
    error_message = "The attachment must target the role's name, the last segment of a role ARN with a path."
  }
}

run "environment_and_log_retention_are_passed_in" {
  command = plan

  variables {
    environment_variables = { APP_ENVIRONMENT = "test" }
    log_retention_days    = 30
  }

  assert {
    condition     = aws_lambda_function.api.environment[0].variables["APP_ENVIRONMENT"] == "test"
    error_message = "environment_variables must reach the API function."
  }

  assert {
    condition     = aws_cloudwatch_log_group.api.retention_in_days == 30 && aws_cloudwatch_log_group.pruner[0].retention_in_days == 30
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

run "a_long_function_name_needs_an_explicit_pruner_name" {
  command = plan

  variables {
    function_name = "example-test-api-with-a-very-long-name-that-nearly-fills-64"
  }

  expect_failures = [var.pruner_function_name]
}

run "an_explicit_pruner_name_admits_a_long_function_name" {
  command = plan

  variables {
    function_name        = "example-test-api-with-a-very-long-name-that-nearly-fills-64"
    pruner_function_name = "example-test-prune"
  }

  assert {
    condition     = aws_lambda_function.pruner[0].function_name == "example-test-prune"
    error_message = "pruner_function_name must name the pruner."
  }

  assert {
    condition     = length(aws_cloudwatch_event_rule.warm_ping[0].name) <= 64
    error_message = "The warm ping rule name must fit EventBridge's 64 character limit whatever the function name."
  }
}
