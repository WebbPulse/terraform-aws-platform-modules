variables {
  role_name = "example-staging-github-actions-deploy"
  subjects  = ["repo:WebbPulse/ExampleRepo:environment:production"]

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

run "the_default_creates_no_alias_invoke_policy" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  assert {
    condition     = keys(aws_iam_policy.this) == ["lambda_zip_deploy"]
    error_message = "With lambda_invoke_aliases empty the module must create no alias invoke policy, so existing callers plan no change."
  }
}

run "one_alias_grants_invoke_on_exactly_that_alias_arn" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "live"
      },
    ]
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["lambda_invoke_aliases"].policy) == {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "LambdaAliasInvoke"
          Effect   = "Allow"
          Action   = "lambda:InvokeFunction"
          Resource = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:live"
        },
      ]
    }
    error_message = "One alias must render exactly one statement granting lambda:InvokeFunction on the alias ARN and nothing else."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.this["lambda_invoke_aliases"].policy, ":*")
    error_message = "The alias invoke policy must never widen the grant to <function_arn>:*."
  }

  assert {
    condition     = aws_iam_policy.this["lambda_invoke_aliases"].name == "example-staging-github-actions-deploy-lambda-invoke-aliases" && aws_iam_role_policy_attachment.this["lambda_invoke_aliases"].role == "example-staging-github-actions-deploy"
    error_message = "The alias invoke grant must live in a managed policy named after the role and attached to it."
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "The alias invoke grant must not create an inline policy."
  }
}

run "several_aliases_list_each_alias_arn_and_no_wildcard" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "live"
      },
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"
        alias        = "live"
      },
    ]
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = []
    }
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["lambda_invoke_aliases"].policy).Statement[0].Resource == [
      "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:live",
      "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live",
    ]
    error_message = "Each alias must be granted by its exact ARN, in input order."
  }

  assert {
    condition     = !strcontains(aws_iam_policy.this["lambda_invoke_aliases"].policy, "*")
    error_message = "No resource in the alias invoke policy may contain a wildcard."
  }

  assert {
    condition     = sort(keys(aws_iam_policy.this)) == tolist(["lambda_invoke_aliases", "lambda_zip_deploy"])
    error_message = "The alias invoke grant must sit beside lambda_zip_deploy without changing its policy."
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement) == 1
    error_message = "lambda_invoke_aliases must not add an invoke statement to the lambda_zip_deploy policy."
  }
}

run "a_wildcard_function_arn_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-*"
        alias        = "live"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "a_qualified_function_arn_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:live"
        alias        = "live"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "a_wildcard_alias_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "*"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "latest_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "$LATEST"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "a_version_number_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "42"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "an_empty_alias_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = ""
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}

run "a_duplicate_entry_is_rejected" {
  command = plan

  variables {
    lambda_invoke_aliases = [
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "live"
      },
      {
        function_arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
        alias        = "live"
      },
    ]
  }

  expect_failures = [var.lambda_invoke_aliases]
}
