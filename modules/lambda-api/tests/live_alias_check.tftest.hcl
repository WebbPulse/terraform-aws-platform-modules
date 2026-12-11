variables {
  name = "example-test"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "lambda/example-test-api/bootstrap.zip"
  }

  environment_variables = {
    APP_ENVIRONMENT = "staging"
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
  target = data.aws_lambda_function.api_live
  values = {
    version           = "9"
    memory_size       = 1024
    timeout           = 29
    runtime           = "python3.13"
    handler           = "run.sh"
    architectures     = ["arm64"]
    layers            = ["arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28"]
    ephemeral_storage = [{ size = 512 }]
    environment = [{
      variables = {
        APP_ENVIRONMENT              = "staging"
        AWS_LAMBDA_EXEC_WRAPPER      = "/opt/bootstrap"
        AWS_LWA_PORT                 = "8080"
        AWS_LWA_READINESS_CHECK_PATH = "/health"
      }
    }]
  }
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

run "a_live_version_matching_the_configuration_passes" {
  command = plan
}

run "a_terraform_only_change_flags_the_live_alias" {
  command = plan

  variables {
    memory_size = 2048
  }

  expect_failures = [check.api_live_alias_serves_current_configuration]
}

run "an_environment_change_flags_the_live_alias" {
  command = plan

  variables {
    environment_variables = {
      APP_ENVIRONMENT = "production"
    }
  }

  expect_failures = [check.api_live_alias_serves_current_configuration]
}

run "an_alias_still_on_latest_before_the_first_deploy_passes" {
  command = plan

  variables {
    memory_size = 2048
  }

  override_data {
    target = data.aws_lambda_function.api_live
    values = {
      version     = "$LATEST"
      memory_size = 1024
    }
  }
}

run "terraform_delivery_publishes_in_the_apply_and_is_not_flagged" {
  command = plan

  variables {
    code_delivery = "terraform"
    memory_size   = 2048
  }
}

run "the_check_can_be_turned_off" {
  command = plan

  variables {
    check_live_alias = false
    memory_size      = 2048
  }
}
