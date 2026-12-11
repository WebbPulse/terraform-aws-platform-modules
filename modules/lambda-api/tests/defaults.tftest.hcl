variables {
  name = "example-test"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "lambda/example-test-api/0123abcd.zip"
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

run "ci_delivery_creates_an_unpublished_arm64_python_zip_from_the_placeholder" {
  command = plan

  assert {
    condition     = length(aws_lambda_function.ci_managed) == 1 && length(aws_lambda_function.terraform_managed) == 0
    error_message = "code_delivery must default to ci, creating only the ci_managed function."
  }

  assert {
    condition     = !aws_lambda_function.ci_managed["api"].publish
    error_message = "With ci delivery Terraform must never publish; the deploy job is the only publisher."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].function_name == "example-test-api"
    error_message = "The API function must default to <name>-api."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].runtime == "python3.13" && aws_lambda_function.ci_managed["api"].architectures == tolist(["arm64"])
    error_message = "The default runtime must be python3.13 on arm64."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].memory_size == 1024 && aws_lambda_function.ci_managed["api"].ephemeral_storage[0].size == 512
    error_message = "The defaults must be 1024 MB of memory and 512 MB of /tmp."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].s3_bucket == null && aws_lambda_function.ci_managed["api"].filename == data.archive_file.placeholder[0].output_path
    error_message = "ci delivery must create the function from the module's placeholder zip by default, reading nothing from S3."
  }

  assert {
    condition     = length(aws_lambda_function.ci_managed["api"].vpc_config) == 0 && length(aws_lambda_function.ci_managed["api"].snap_start) == 0
    error_message = "No VPC and no SnapStart by default."
  }

  assert {
    condition     = aws_cloudwatch_log_group.this["api"].name == "/aws/lambda/example-test-api" && aws_cloudwatch_log_group.this["api"].retention_in_days == 14
    error_message = "The API log group must be the function's default group with 14 days of retention."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].reserved_concurrent_executions == -1
    error_message = "Reserved concurrency must be unset by default."
  }
}

run "the_module_creates_the_api_role_and_no_worker_role" {
  command = plan

  assert {
    condition     = aws_iam_role.this["api"].name == "example-test-api" && length(aws_iam_role.this) == 1
    error_message = "Only the <name>-api role must exist without workers."
  }

  assert {
    condition     = jsondecode(aws_iam_role.this["api"].assume_role_policy).Statement[0].Principal.Service == "lambda.amazonaws.com"
    error_message = "The role must trust Lambda."
  }

  assert {
    condition     = output.worker_role_name == null && output.workers == {}
    error_message = "No worker outputs without workers."
  }
}

run "the_alias_is_live_and_feeds_the_http_api" {
  command = plan

  assert {
    condition     = aws_lambda_alias.ci_managed["api/live"].name == "live" && length(aws_lambda_alias.ci_managed) == 1
    error_message = "The API function must get exactly the live alias."
  }

  assert {
    condition     = output.alias_name == "live" && output.http_api_integration.lambda_qualifier == "live"
    error_message = "http_api_integration must carry the alias name as lambda_qualifier."
  }

  assert {
    condition     = output.http_api_integration.lambda_function_name == "example-test-api" && output.http_api_integration.lambda_permission_statement_id == null
    error_message = "http_api_integration must name the function and leave the statement id to http-api by default."
  }

  assert {
    condition     = output.deploy_targets == { "example-test-api" = ["live"] }
    error_message = "deploy_targets must map the API function to its live alias."
  }
}

run "the_warm_ping_invokes_the_alias_every_five_minutes" {
  command = plan

  assert {
    condition     = aws_cloudwatch_event_rule.warm_ping[0].name == "example-test-warm-ping" && aws_cloudwatch_event_rule.warm_ping[0].schedule_expression == "rate(5 minutes)"
    error_message = "The warm ping must be <name>-warm-ping at rate(5 minutes) by default."
  }

  assert {
    condition     = aws_lambda_permission.warm_ping[0].qualifier == "live" && aws_lambda_permission.warm_ping[0].principal == "events.amazonaws.com"
    error_message = "EventBridge must be allowed to invoke the alias, not the unqualified function."
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_target.warm_ping[0].input).rawPath == "/health" && jsondecode(aws_cloudwatch_event_target.warm_ping[0].input).requestContext.http.method == "GET"
    error_message = "The warm ping must be an HTTP API 2.0 GET of /health by default."
  }
}

run "the_pruner_runs_on_its_schedule_keeping_three_and_is_not_invoked_by_ci_applies" {
  command = plan

  assert {
    condition     = aws_lambda_function.pruner[0].function_name == "example-test-prune"
    error_message = "The pruner must default to <name>-prune."
  }

  assert {
    condition     = aws_lambda_function.pruner[0].environment[0].variables["PRUNE_FUNCTION_NAMES"] == "example-test-api" && aws_lambda_function.pruner[0].environment[0].variables["PRUNE_KEEP_VERSIONS"] == "3"
    error_message = "The pruner must prune the API function and keep the newest 3 versions by default."
  }

  assert {
    condition     = aws_cloudwatch_event_rule.prune[0].schedule_expression == "rate(1 day)" && jsondecode(aws_cloudwatch_event_target.prune[0].input).keep_versions == 3
    error_message = "The pruner must run daily with keep_versions in its input."
  }

  assert {
    condition     = length(aws_lambda_invocation.prune) == 0
    error_message = "With ci delivery Terraform never moves an alias, so it must not invoke the pruner."
  }
}

run "an_oversized_environment_fails_the_plan" {
  command = plan

  variables {
    environment_variables = { BLOB = format("%04100d", 0) }
  }

  expect_failures = [aws_lambda_function.ci_managed]
}

run "an_environment_just_under_the_limit_plans" {
  command = plan

  variables {
    environment_variables = { BLOB = format("%03900d", 0) }
  }

  assert {
    condition     = length(aws_lambda_function.ci_managed["api"].environment[0].variables["BLOB"]) == 3900
    error_message = "An environment under 4096 bytes as JSON must plan."
  }
}
