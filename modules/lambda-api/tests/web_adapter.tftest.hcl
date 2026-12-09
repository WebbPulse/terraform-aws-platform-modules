variables {
  name = "example-test"

  artifact = {
    s3_bucket         = "example-test-lambda-artifacts"
    s3_key            = "lambda/example-test-api/0123abcd.zip"
    s3_object_version = ""
    source_code_hash  = "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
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

run "the_api_function_runs_run_sh_behind_the_pinned_web_adapter" {
  command = plan

  assert {
    condition     = aws_lambda_function.ci_managed["api"].handler == "run.sh"
    error_message = "The default handler must be the run.sh startup script."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].layers == tolist(["arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28"])
    error_message = "The pinned arm64 Web Adapter layer must be the only layer by default."
  }

  assert {
    condition = aws_lambda_function.ci_managed["api"].environment[0].variables == tomap({
      AWS_LAMBDA_EXEC_WRAPPER      = "/opt/bootstrap"
      AWS_LWA_PORT                 = "8080"
      AWS_LWA_READINESS_CHECK_PATH = "/health"
    })
    error_message = "The adapter's exec wrapper, port and readiness path must be set."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].s3_object_version == null && aws_lambda_function.ci_managed["api"].source_code_hash == "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
    error_message = "An empty object version from an unversioned bucket must be dropped, and the hash passed through."
  }
}

run "adapter_inputs_and_app_environment_merge" {
  command = plan

  variables {
    web_adapter_port                 = 8000
    web_adapter_readiness_check_path = "/api/health"
    layers                           = ["arn:aws:lambda:us-west-2:123456789012:layer:deps:3"]
    environment_variables = {
      APP_ENV                 = "test"
      AWS_LWA_ASYNC_INIT      = "true"
      AWS_LWA_PORT            = "8000"
      DOMAIN                  = "catalog"
      RUN_STARTUP_TASKS       = "false"
      PYTHONDONTWRITEBYTECODE = "1"
    }
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].layers == tolist(["arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28", "arn:aws:lambda:us-west-2:123456789012:layer:deps:3"])
    error_message = "Further layers must come after the adapter layer."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].environment[0].variables["AWS_LWA_READINESS_CHECK_PATH"] == "/api/health" && aws_lambda_function.ci_managed["api"].environment[0].variables["AWS_LWA_ASYNC_INIT"] == "true" && aws_lambda_function.ci_managed["api"].environment[0].variables["APP_ENV"] == "test"
    error_message = "The adapter settings and the app's own variables must both reach the function."
  }
}

run "a_null_layer_arn_turns_the_adapter_off" {
  command = plan

  variables {
    web_adapter_layer_arn = null
    handler               = "app.lambda_handler.handler"
  }

  assert {
    condition     = length(aws_lambda_function.ci_managed["api"].layers) == 0 && length(aws_lambda_function.ci_managed["api"].environment) == 0
    error_message = "Without the adapter there must be no layer and no exec wrapper."
  }
}

run "five_further_layers_are_refused_while_the_adapter_is_on" {
  command = plan

  variables {
    layers = [for i in range(5) : "arn:aws:lambda:us-west-2:123456789012:layer:l${i}:1"]
  }

  expect_failures = [var.layers]
}

run "a_worker_can_run_behind_the_adapter_too" {
  command = plan

  variables {
    workers = {
      events = {
        handler     = "worker.sh"
        web_adapter = true
        environment_variables = {
          AWS_LWA_PASS_THROUGH_PATH = "/events"
        }
      }
    }
  }

  assert {
    condition     = aws_lambda_function.ci_managed["events"].layers == tolist(["arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28"])
    error_message = "A web_adapter worker must get the adapter layer."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["events"].environment[0].variables["AWS_LAMBDA_EXEC_WRAPPER"] == "/opt/bootstrap" && aws_lambda_function.ci_managed["events"].environment[0].variables["AWS_LWA_PASS_THROUGH_PATH"] == "/events"
    error_message = "A web_adapter worker must get the exec wrapper and its own pass-through path."
  }
}

run "a_plain_worker_gets_no_adapter" {
  command = plan

  variables {
    workers = {
      events = {
        handler = "app.worker.handler"
      }
    }
  }

  assert {
    condition     = length(aws_lambda_function.ci_managed["events"].layers) == 0 && length(aws_lambda_function.ci_managed["events"].environment) == 0
    error_message = "A worker without web_adapter must get neither the layer nor the exec wrapper."
  }
}

run "a_hex_hash_is_refused" {
  command = plan

  variables {
    artifact = {
      s3_bucket        = "example-test-lambda-artifacts"
      s3_key           = "lambda/example-test-api/0123abcd.zip"
      source_code_hash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  }

  expect_failures = [var.artifact]
}
