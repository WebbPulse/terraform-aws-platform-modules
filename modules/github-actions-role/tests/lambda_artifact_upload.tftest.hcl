variables {
  role_name = "example-staging-github-actions-deploy"
  subjects  = ["repo:WebbPulse/ExampleRepo:environment:staging"]

  create_oidc_provider = false
  oidc_provider_arn    = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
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

run "the_defaults_grant_exactly_the_two_upload_statements_on_the_platform_bucket" {
  command = plan

  variables {
    lambda_artifact_upload = {}
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["lambda_artifact_upload"].policy).Statement == [
      {
        Sid      = "LambdaArtifactList"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = "arn:aws:s3:::webbpulse-lambda-artifacts-123456789012-us-west-2"
      },
      {
        Sid      = "LambdaArtifactReadWrite"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject"]
        Resource = "arn:aws:s3:::webbpulse-lambda-artifacts-123456789012-us-west-2/lambda/*"
      },
    ]
    error_message = "lambda_artifact_upload = {} must grant ListBucket on the caller account's artifact bucket in the provider's region and the object reads and puts under lambda/, exactly as Standupless writes them by hand."
  }

  assert {
    condition     = aws_iam_policy.this["lambda_artifact_upload"].name == "example-staging-github-actions-deploy-lambda-artifact-upload" && keys(aws_iam_role_policy_attachment.this) == ["lambda_artifact_upload"]
    error_message = "The upload preset must render into one attached managed policy named after the role and the preset."
  }

  assert {
    condition     = output.lambda_artifact_bucket_name == "webbpulse-lambda-artifacts-123456789012-us-west-2"
    error_message = "lambda_artifact_bucket_name must return the bucket the grant names, so products stop rebuilding the convention."
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "The upload preset must not create an inline policy."
  }
}

run "overrides_reach_the_bucket_and_the_object_grant" {
  command = plan

  variables {
    lambda_artifact_upload = {
      prefix     = "lambda/api/"
      account_id = "111122223333"
      region     = "eu-west-1"
    }
  }

  assert {
    condition = [for s in jsondecode(aws_iam_policy.this["lambda_artifact_upload"].policy).Statement : s.Resource] == [
      "arn:aws:s3:::webbpulse-lambda-artifacts-111122223333-eu-west-1",
      "arn:aws:s3:::webbpulse-lambda-artifacts-111122223333-eu-west-1/lambda/api/*",
    ]
    error_message = "prefix, account_id and region must each reach the bucket and object ARNs."
  }

  assert {
    condition     = output.lambda_artifact_bucket_name == "webbpulse-lambda-artifacts-111122223333-eu-west-1"
    error_message = "lambda_artifact_bucket_name must follow account_id and region."
  }
}

run "the_preset_is_off_by_default" {
  command = plan

  variables {
    codeartifact_read = {}
  }

  assert {
    condition     = keys(aws_iam_policy.this) == ["codeartifact_read"] && output.lambda_artifact_bucket_name == null
    error_message = "With lambda_artifact_upload null the module must grant no upload and return no bucket name."
  }
}

run "a_prefix_without_a_trailing_slash_is_rejected" {
  command = plan

  variables {
    lambda_artifact_upload = {
      prefix = "lambda"
    }
  }

  expect_failures = [var.lambda_artifact_upload]
}

run "a_wildcard_prefix_is_rejected" {
  command = plan

  variables {
    lambda_artifact_upload = {
      prefix = "lambda/*/"
    }
  }

  expect_failures = [var.lambda_artifact_upload]
}

run "a_leading_slash_prefix_is_rejected" {
  command = plan

  variables {
    lambda_artifact_upload = {
      prefix = "/lambda/"
    }
  }

  expect_failures = [var.lambda_artifact_upload]
}

run "a_short_account_id_is_rejected" {
  command = plan

  variables {
    lambda_artifact_upload = {
      account_id = "12345678901"
    }
  }

  expect_failures = [var.lambda_artifact_upload]
}

run "an_invalid_region_is_rejected" {
  command = plan

  variables {
    lambda_artifact_upload = {
      region = "us_west_2"
    }
  }

  expect_failures = [var.lambda_artifact_upload]
}
