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

run "the_worker_shares_the_artifact_with_its_own_handler" {
  command = plan

  variables {
    environment_variables = { APP_ENVIRONMENT = "test", ROLE = "api" }

    worker = {
      function_name         = "example-test-worker"
      handler               = "app.worker.handler"
      environment_variables = { ROLE = "worker" }
    }
  }

  assert {
    condition     = aws_lambda_function.worker[0].handler == "app.worker.handler"
    error_message = "The worker must run its own handler."
  }

  assert {
    condition     = aws_lambda_function.worker[0].s3_bucket == aws_lambda_function.api.s3_bucket && aws_lambda_function.worker[0].s3_key == aws_lambda_function.api.s3_key
    error_message = "The worker must run the same artifact as the API function."
  }

  assert {
    condition     = aws_lambda_function.worker[0].publish && aws_lambda_alias.worker[0].name == "live"
    error_message = "The worker must publish and carry the live alias too."
  }

  assert {
    condition     = aws_lambda_function.worker[0].environment[0].variables["ROLE"] == "worker" && aws_lambda_function.worker[0].environment[0].variables["APP_ENVIRONMENT"] == "test"
    error_message = "The worker's environment must merge its own variables over the shared ones."
  }

  assert {
    condition     = aws_lambda_function.worker[0].role == "arn:aws:iam::123456789012:role/service/example-test-api"
    error_message = "The worker must default to the API function's role."
  }

  assert {
    condition     = aws_lambda_function.worker[0].memory_size == 1024 && aws_lambda_function.worker[0].timeout == 60
    error_message = "The worker must default to 1024 MB and 60 seconds."
  }

  assert {
    condition     = aws_lambda_function.pruner[0].environment[0].variables["PRUNE_FUNCTION_NAMES"] == "example-test-api,example-test-worker"
    error_message = "The pruner must prune the worker as well."
  }

  assert {
    condition     = aws_cloudwatch_log_group.worker[0].name == "/aws/lambda/example-test-worker"
    error_message = "The worker must get its own log group."
  }
}

run "the_worker_can_run_as_another_role" {
  command = plan

  variables {
    worker = {
      function_name = "example-test-worker"
      handler       = "app.worker.handler"
      role_arn      = "arn:aws:iam::123456789012:role/example-test-worker"
    }
  }

  assert {
    condition     = aws_lambda_function.worker[0].role == "arn:aws:iam::123456789012:role/example-test-worker"
    error_message = "worker.role_arn must override the shared role."
  }
}

run "the_worker_cannot_share_the_api_function_name" {
  command = plan

  variables {
    worker = {
      function_name = "example-test-api"
      handler       = "app.worker.handler"
    }
  }

  expect_failures = [var.worker]
}
