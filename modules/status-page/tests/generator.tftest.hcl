variables {
  name  = "example-staging-status"
  title = "Example status"

  components = {
    runs = {
      name       = "Runs"
      position   = 2
      alarm_arns = ["arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-runs-start-latency"]
    }
    api = {
      name        = "Control API"
      description = "The public API"
      position    = 1
      alarm_arns = [
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-5xx",
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-latency",
      ]
    }
  }

  generator = {
    code = {
      s3_bucket = "example-staging-lambda-artifacts"
      s3_key    = "status-page/seed.zip"
    }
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

run "the_handler_gets_the_full_status_page_contract" {
  command = plan

  assert {
    condition = toset(keys(local.handler_environment)) == toset([
      "STATUS_PAGE_NAME",
      "STATUS_PAGE_TITLE",
      "STATUS_PAGE_URL",
      "STATUS_PAGE_BUCKET",
      "STATUS_PAGE_DISTRIBUTION_ID",
      "STATUS_PAGE_INVALIDATE_ON_CHANGE",
      "STATUS_PAGE_CACHE_MAX_AGE_SECONDS",
      "STATUS_PAGE_TABLE_NAME",
      "STATUS_PAGE_HISTORY_DAYS",
      "STATUS_PAGE_COMPONENTS",
    ])
    error_message = "The generator environment must carry exactly the STATUS_PAGE_* keys agreed with the webbpulse-python handler; a missing or renamed key breaks the handler at runtime."
  }

  assert {
    condition     = local.handler_environment.STATUS_PAGE_CACHE_MAX_AGE_SECONDS == "60" && local.handler_environment.STATUS_PAGE_INVALIDATE_ON_CHANGE == "false" && local.handler_environment.STATUS_PAGE_HISTORY_DAYS == "90"
    error_message = "The defaults must be a 60 second max-age, no invalidations and 90 days of history."
  }

  assert {
    condition     = local.handler_environment.STATUS_PAGE_TABLE_NAME == "example-staging-status-incidents"
    error_message = "The incidents table must be named <name>-incidents."
  }
}

run "components_reach_the_handler_in_position_order" {
  command = plan

  assert {
    condition     = [for component in jsondecode(local.handler_environment.STATUS_PAGE_COMPONENTS) : component.key] == ["api", "runs"]
    error_message = "STATUS_PAGE_COMPONENTS must be ordered by position, then key, because the handler renders them in array order."
  }

  assert {
    condition     = jsondecode(local.handler_environment.STATUS_PAGE_COMPONENTS)[0] == { key = "api", name = "Control API", description = "The public API", alarm_arns = ["arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-5xx", "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-latency"] }
    error_message = "Each component entry must carry key, name, description and alarm_arns and nothing else."
  }
}

run "a_zip_generator_defaults_to_the_webbpulse_python_entry_point_on_arm64" {
  command = plan

  assert {
    condition     = module.generator.function_name == "example-staging-status-generator"
    error_message = "The generator must be named <name>-generator."
  }

  assert {
    condition     = local.is_image == false && var.generator.handler == "webbpulse.status_page.handler.handler" && var.generator.runtime == "python3.13"
    error_message = "A Zip generator must default to python3.13 and webbpulse.status_page.handler.handler, the entry point webbpulse-python ships."
  }

  assert {
    condition     = var.generator.architectures[0] == "arm64"
    error_message = "The generator must default to arm64, the cheaper architecture."
  }
}

run "an_image_generator_drops_runtime_and_handler" {
  command = plan

  variables {
    generator = {
      package_type = "Image"
      code = {
        image_uri = "123456789012.dkr.ecr.us-west-2.amazonaws.com/status-page@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      }
    }
  }

  assert {
    condition     = local.is_image
    error_message = "package_type = Image must switch the module to image mode so runtime and handler are left null, which lambda-function requires."
  }
}

run "an_image_tag_is_refused" {
  command = plan

  variables {
    generator = {
      package_type = "Image"
      code = {
        image_uri = "123456789012.dkr.ecr.us-west-2.amazonaws.com/status-page:latest"
      }
    }
  }

  expect_failures = [var.generator]
}

run "a_status_page_environment_override_is_refused" {
  command = plan

  variables {
    generator = {
      code = {
        s3_bucket = "example-staging-lambda-artifacts"
        s3_key    = "status-page/seed.zip"
      }
      environment_variables = {
        STATUS_PAGE_BUCKET = "elsewhere"
      }
    }
  }

  expect_failures = [var.generator]
}

run "the_generator_can_read_alarms_and_write_only_objects" {
  command = plan

  assert {
    condition     = toset(flatten([for statement in data.aws_iam_policy_document.generator.statement : statement.actions])) == toset(["cloudwatch:DescribeAlarms", "s3:PutObject"])
    error_message = "By default the generator must be able to read alarm state and publish objects, and nothing else beyond its logs and its table."
  }

  assert {
    condition     = length(data.aws_iam_policy_document.generator.statement) == 2
    error_message = "Without invalidate_on_change the generator must not be able to create billed invalidations."
  }
}

run "invalidate_on_change_grants_invalidation_and_tells_the_handler" {
  command = plan

  variables {
    invalidate_on_change = true
  }

  assert {
    condition     = contains(flatten([for statement in data.aws_iam_policy_document.generator.statement : statement.actions]), "cloudfront:CreateInvalidation")
    error_message = "invalidate_on_change must grant cloudfront:CreateInvalidation."
  }

  assert {
    condition     = local.handler_environment.STATUS_PAGE_INVALIDATE_ON_CHANGE == "true"
    error_message = "invalidate_on_change must reach the handler as STATUS_PAGE_INVALIDATE_ON_CHANGE = true."
  }
}

run "a_zero_reservation_is_refused" {
  command = plan

  variables {
    generator = {
      code = {
        s3_bucket = "example-staging-lambda-artifacts"
        s3_key    = "status-page/seed.zip"
      }
      reserved_concurrency = 0
    }
  }

  expect_failures = [var.generator]
}
