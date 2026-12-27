mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-west-2:123456789012:function:mock"
      invoke_arn = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:mock/invocations"
    }
  }

  mock_resource "aws_lambda_function_url" {
    defaults = {
      function_url = "https://mocklogin.lambda-url.us-west-2.on.aws/"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/mock"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/mock"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::123456789012:function/mock"
    }
  }

  mock_resource "aws_lambda_invocation" {
    defaults = {
      result = "{\"public_key_pem\":\"-----BEGIN PUBLIC KEY-----\\nMOCK\\n-----END PUBLIC KEY-----\\n\"}"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_kms_alias" {
    defaults = {
      arn            = "arn:aws:kms:us-west-2:123456789012:alias/aws/ssm"
      target_key_arn = "arn:aws:kms:us-west-2:123456789012:key/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
      target_key_id  = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
    }
  }
}

variables {
  name           = "example-staging"
  cookie_domain  = "staging.example.com"
  site_host      = "www.staging.example.com"
  allowed_emails = ["owner@example.com"]
}

run "the_first_version_is_applied" {
  command = apply

  variables {
    origin_verify_version = 1
  }

  assert {
    condition     = aws_ssm_parameter.origin_verify.value_wo_version == 1 && aws_lambda_function.authorizer.environment[0].variables.ORIGIN_VERIFY_VERSION == "1"
    error_message = "The applied parameter and the authorizer environment must both start at version 1, so the next run plans a change from it."
  }
}

run "raising_the_version_plans_a_change_to_the_parameter_and_the_authorizer" {
  command = plan

  variables {
    origin_verify_version = 2
  }

  assert {
    condition     = aws_ssm_parameter.origin_verify.value_wo_version == 2
    error_message = "Raising origin_verify_version must change the SSM parameter, which writes the new value."
  }

  assert {
    condition     = aws_lambda_function.authorizer.environment[0].variables.ORIGIN_VERIFY_VERSION == "2"
    error_message = "Raising origin_verify_version must change the authorizer function, or its warm execution environments keep accepting the old value."
  }

  assert {
    condition     = length([for k, v in aws_lambda_function.login.environment[0].variables : k if startswith(k, "ORIGIN_VERIFY")]) == 0
    error_message = "The login Lambda never reads the origin verification value. If it starts to, it must also carry ORIGIN_VERIFY_VERSION so a rotation recycles it."
  }

  assert {
    condition     = coalesce(aws_lambda_function.authorizer.publish, false) == false
    error_message = "The HTTP API invokes the unqualified authorizer function, so it must not publish versions that could keep serving the old value."
  }
}
