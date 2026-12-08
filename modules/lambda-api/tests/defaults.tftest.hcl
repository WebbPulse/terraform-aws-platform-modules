variables {
  function_name = "example-test-api"
  role_arn      = "arn:aws:iam::123456789012:role/service/example-test-api"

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

run "the_api_function_is_a_published_arm64_python_zip_from_s3" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.publish
    error_message = "The API function must publish a version on every change, or the alias has nothing to point at."
  }

  assert {
    condition     = aws_lambda_function.api.runtime == "python3.13" && aws_lambda_function.api.architectures == tolist(["arm64"])
    error_message = "The default runtime must be python3.13 on arm64."
  }

  assert {
    condition     = aws_lambda_function.api.memory_size == 1024
    error_message = "The default memory size must be 1024 MB."
  }

  assert {
    condition     = aws_lambda_function.api.s3_bucket == "example-test-lambda-artifacts" && aws_lambda_function.api.s3_key == "lambda/example-test-api/0123abcd.zip"
    error_message = "The package must come from the artifact bucket and key unchanged."
  }

  assert {
    condition     = aws_lambda_function.api.role == "arn:aws:iam::123456789012:role/service/example-test-api"
    error_message = "The function must run as the role passed in."
  }

  assert {
    condition     = length(aws_lambda_function.api.vpc_config) == 0
    error_message = "No VPC config by default."
  }

  assert {
    condition     = length(aws_lambda_function.api.snap_start) == 0
    error_message = "SnapStart must be off by default."
  }

  assert {
    condition     = aws_cloudwatch_log_group.api.name == "/aws/lambda/example-test-api" && aws_cloudwatch_log_group.api.retention_in_days == 14
    error_message = "The API log group must be the function's default group with the given retention."
  }
}

run "the_alias_is_live_and_feeds_the_http_api" {
  command = plan

  assert {
    condition     = aws_lambda_alias.api.name == "live"
    error_message = "The alias must default to live."
  }

  assert {
    condition     = output.alias_name == "live" && output.http_api_integration.lambda_qualifier == "live"
    error_message = "The http_api_integration output must carry the alias name as lambda_qualifier, or the http-api permission is not scoped to the alias."
  }

  assert {
    condition     = output.http_api_integration.lambda_function_name == "example-test-api"
    error_message = "The http_api_integration output must name the function."
  }
}

run "the_warm_ping_invokes_the_alias_every_five_minutes" {
  command = plan

  assert {
    condition     = aws_cloudwatch_event_rule.warm_ping[0].schedule_expression == "rate(5 minutes)"
    error_message = "The warm ping must run at rate(5 minutes) by default."
  }

  assert {
    condition     = aws_lambda_permission.warm_ping[0].qualifier == "live" && aws_lambda_permission.warm_ping[0].principal == "events.amazonaws.com"
    error_message = "EventBridge must be allowed to invoke the alias, not the unqualified function."
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_target.warm_ping[0].input).rawPath == "/health"
    error_message = "The warm ping must request /health by default."
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_target.warm_ping[0].input).requestContext.http.method == "GET"
    error_message = "The warm ping must be an HTTP API 2.0 GET request."
  }
}

run "the_pruner_covers_the_api_function_only_without_a_worker" {
  command = plan

  assert {
    condition     = aws_lambda_function.pruner[0].function_name == "example-test-api-prune"
    error_message = "The pruner must default to <function_name>-prune."
  }

  assert {
    condition     = aws_lambda_function.pruner[0].environment[0].variables["PRUNE_FUNCTION_NAMES"] == "example-test-api"
    error_message = "Without a worker the pruner must prune only the API function."
  }

  assert {
    condition     = aws_cloudwatch_event_rule.prune[0].schedule_expression == "rate(1 day)"
    error_message = "The pruner backstop must run daily by default."
  }

  assert {
    condition     = jsondecode(aws_lambda_invocation.prune[0].input).function_names == ["example-test-api"]
    error_message = "The apply-time prune must name the API function."
  }

  assert {
    condition     = length(aws_lambda_function.worker) == 0 && output.worker_alias_arn == null
    error_message = "No worker must be created by default."
  }
}
