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

run "settings_are_not_published_by_default" {
  command = plan

  assert {
    condition = (
      length(aws_lambda_function.settings_publisher) == 0 &&
      length(aws_iam_role.settings_publisher) == 0 &&
      length(aws_iam_role_policy.settings_publisher) == 0 &&
      length(aws_cloudwatch_log_group.settings_publisher) == 0 &&
      length(aws_lambda_invocation.publish_settings) == 0
    )
    error_message = "With publish_settings_changes off the module must create nothing for it, so existing plans do not change."
  }

  assert {
    condition     = output.settings_publisher_function_name == null && output.settings_publisher_log_group_name == null
    error_message = "The settings publisher outputs must be null when publish_settings_changes is off."
  }
}

run "opting_in_publishes_each_function_and_checks_the_api" {
  command = plan

  variables {
    publish_settings_changes = true
    workers = {
      stream = {
        handler       = "app.stream.handler"
        extra_aliases = ["orders"]
      }
    }
  }

  assert {
    condition     = aws_lambda_function.settings_publisher[0].function_name == "example-test-settings" && output.settings_publisher_log_group_name == "/aws/lambda/example-test-settings"
    error_message = "The settings publisher must default to <name>-settings."
  }

  assert {
    condition     = toset(keys(aws_lambda_invocation.publish_settings)) == toset(["api", "stream"])
    error_message = "Every function must be published on its own, so one failure does not block the others."
  }

  assert {
    condition     = jsondecode(aws_lambda_invocation.publish_settings["stream"].input).aliases == ["live", "orders"]
    error_message = "Every alias of a function must move, extra aliases included."
  }

  assert {
    condition     = jsondecode(jsondecode(aws_lambda_invocation.publish_settings["api"].input).health_event).rawPath == "/health"
    error_message = "The API version must answer the warm ping event before it serves."
  }

  assert {
    condition     = jsondecode(aws_lambda_invocation.publish_settings["stream"].input).health_event == null
    error_message = "A worker must never be invoked as a health check, because that would run its job."
  }

  assert {
    condition     = !aws_lambda_function.ci_managed["api"].publish
    error_message = "The CI-managed function must keep publish off, or an apply could freeze code no deploy made live."
  }
}

run "the_publisher_can_touch_only_this_modules_functions" {
  command = plan

  variables {
    publish_settings_changes = true
    workers = {
      stream = { handler = "app.stream.handler" }
    }
  }

  assert {
    condition = alltrue([
      for statement in local.settings_publisher_grants : alltrue([
        for arn in flatten([statement.Resource]) : anytrue([
          for name in ["example-test-api", "example-test-stream"] :
          arn == "arn:aws:lambda:us-west-2:123456789012:function:${name}" || startswith(arn, "arn:aws:lambda:us-west-2:123456789012:function:${name}:")
        ])
      ])
    ])
    error_message = "Every Lambda grant must name one of this module's functions."
  }

  assert {
    condition = [
      for statement in local.settings_publisher_grants : statement.Resource
      if contains(statement.Action, "lambda:InvokeFunction")
    ] == [["arn:aws:lambda:us-west-2:123456789012:function:example-test-api:*"]]
    error_message = "The publisher may invoke versions of the API function only."
  }
}

run "terraform_delivery_refuses_the_publisher" {
  command = plan

  variables {
    code_delivery            = "terraform"
    publish_settings_changes = true
  }

  expect_failures = [var.publish_settings_changes]
}

run "an_explicit_publisher_name_is_honoured" {
  command = plan

  variables {
    publish_settings_changes         = true
    settings_publisher_function_name = "example-test-custom"
  }

  assert {
    condition     = output.settings_publisher_function_name == "example-test-custom" && aws_iam_role.settings_publisher[0].name == "example-test-custom"
    error_message = "settings_publisher_function_name must name the function and its role."
  }
}

run "an_invalid_publisher_name_is_refused" {
  command = plan

  variables {
    settings_publisher_function_name = "not a name"
  }

  expect_failures = [var.settings_publisher_function_name]
}

run "only_versioned_settings_trigger_a_publish" {
  command = plan

  variables {
    publish_settings_changes       = true
    environment_variables          = { ISSUER = "new" }
    reserved_concurrent_executions = 50
  }

  override_resource {
    target          = aws_iam_role.this
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/example-test" }
  }

  assert {
    condition     = aws_lambda_invocation.publish_settings["api"].triggers.settings == sha256(jsonencode(local.versioned_settings["api"]))
    error_message = "The invocation must run again exactly when a versioned setting changes."
  }

  assert {
    condition     = local.versioned_settings["api"].environment_variables == aws_lambda_function.ci_managed["api"].environment[0].variables
    error_message = "The trigger must follow the whole environment the function gets, Web Adapter variables included."
  }

  assert {
    condition = toset(keys(local.versioned_settings["api"])) == toset([
      "architectures", "environment_variables", "ephemeral_storage_size", "handler", "layers", "logging",
      "memory_size", "role", "runtime", "snapstart", "timeout", "tracing_mode", "vpc_config",
    ])
    error_message = "Code and reserved concurrency are not versioned settings, so they must not trigger a publish."
  }
}
