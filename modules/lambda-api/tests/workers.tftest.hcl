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

run "workers_get_their_own_settings_the_shared_role_and_extra_aliases" {
  command = plan

  variables {
    environment_variables = { APP_ENV = "test" }
    workers = {
      export = {
        handler                = "app.export.handler"
        timeout                = 900
        memory_size            = 2048
        ephemeral_storage_size = 2048
        environment_variables  = { JOB = "export" }
      }
      stream = {
        function_name                  = "legacy-stream-consumer"
        handler                        = "app.stream.handler"
        extra_aliases                  = ["orders", "payments"]
        reserved_concurrent_executions = 5
      }
    }
  }

  assert {
    condition     = aws_lambda_function.ci_managed["export"].function_name == "example-test-export" && aws_lambda_function.ci_managed["stream"].function_name == "legacy-stream-consumer"
    error_message = "A worker must default to <name>-<key>, and honour an explicit function_name."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["export"].timeout == 900 && aws_lambda_function.ci_managed["export"].memory_size == 2048 && aws_lambda_function.ci_managed["export"].ephemeral_storage[0].size == 2048
    error_message = "A worker's timeout, memory and /tmp must be its own."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["export"].environment[0].variables == tomap({ APP_ENV = "test", JOB = "export" })
    error_message = "A worker's environment must merge its own over the shared one, without the adapter's."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["stream"].reserved_concurrent_executions == 5 && aws_lambda_function.ci_managed["export"].reserved_concurrent_executions == -1
    error_message = "Reserved concurrency must be opt-in per worker."
  }

  assert {
    condition     = aws_iam_role.this["worker"].name == "example-test-worker" && length(aws_iam_role.this) == 2
    error_message = "Every worker must share one <name>-worker role, separate from the API role."
  }

  assert {
    condition     = toset(keys(aws_lambda_alias.ci_managed)) == toset(["api/live", "export/live", "stream/live", "stream/orders", "stream/payments"])
    error_message = "Each function must get live, and the stream worker its extra aliases."
  }

  assert {
    condition = output.deploy_targets == {
      "example-test-api"       = ["live"]
      "example-test-export"    = ["live"]
      "legacy-stream-consumer" = ["live", "orders", "payments"]
    }
    error_message = "deploy_targets must map every function name to live plus its extra aliases."
  }

  assert {
    condition     = aws_lambda_function.pruner[0].environment[0].variables["PRUNE_FUNCTION_NAMES"] == "example-test-api,example-test-export,legacy-stream-consumer"
    error_message = "The pruner must cover the API function and every worker."
  }

  assert {
    condition     = output.workers["stream"].role_name == "example-test-worker" && keys(output.workers["stream"].extra_alias_arns) == ["orders", "payments"]
    error_message = "The workers output must carry the role name and each extra alias."
  }
}

run "a_queue_visibility_timeout_under_six_times_the_timeout_is_refused" {
  command = plan

  variables {
    workers = {
      export = {
        handler                        = "app.export.handler"
        timeout                        = 300
        sqs_visibility_timeout_seconds = 900
      }
    }
  }

  expect_failures = [var.workers]
}

run "a_queue_visibility_timeout_of_six_times_the_timeout_plans" {
  command = plan

  variables {
    workers = {
      export = {
        handler                        = "app.export.handler"
        timeout                        = 150
        sqs_visibility_timeout_seconds = 900
      }
    }
  }

  assert {
    condition     = aws_lambda_function.ci_managed["export"].timeout == 150
    error_message = "A visibility timeout of exactly six times the timeout must plan."
  }
}

run "an_extra_alias_named_like_the_main_alias_is_refused" {
  command = plan

  variables {
    workers = {
      stream = {
        handler       = "app.stream.handler"
        extra_aliases = ["live"]
      }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_keyed_api_is_refused" {
  command = plan

  variables {
    workers = {
      api = {
        handler = "app.stream.handler"
      }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_timeout_over_900_is_refused" {
  command = plan

  variables {
    workers = {
      export = {
        handler = "app.export.handler"
        timeout = 901
      }
    }
  }

  expect_failures = [var.workers]
}
