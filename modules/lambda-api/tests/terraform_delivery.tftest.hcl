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

run "terraform_delivery_publishes_and_moves_every_alias_in_the_apply" {
  command = plan

  variables {
    code_delivery = "terraform"
    workers = {
      stream = {
        handler       = "app.stream.handler"
        extra_aliases = ["orders"]
      }
    }
  }

  assert {
    condition     = length(aws_lambda_function.ci_managed) == 0 && length(aws_lambda_function.terraform_managed) == 2
    error_message = "terraform delivery must create only terraform_managed functions."
  }

  assert {
    condition     = alltrue([for f in aws_lambda_function.terraform_managed : f.publish])
    error_message = "terraform delivery must publish on every change."
  }

  assert {
    condition     = toset(keys(aws_lambda_alias.terraform_managed)) == toset(["api/live", "stream/live", "stream/orders"])
    error_message = "terraform delivery must manage every alias, extra aliases included."
  }

  assert {
    condition     = length(aws_lambda_invocation.prune) == 1
    error_message = "terraform delivery must prune whenever any alias moves."
  }
}
