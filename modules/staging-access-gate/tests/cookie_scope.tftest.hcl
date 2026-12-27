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

run "the_default_domain_scope_leaves_both_lambda_environments_exactly_as_before" {
  command = apply

  assert {
    condition     = !contains(keys(aws_lambda_function.login.environment[0].variables), "COOKIE_SCOPE")
    error_message = "With the default cookie_scope the login Lambda environment must not gain a key, or every existing caller sees an environment diff on upgrade."
  }

  assert {
    condition     = sort(keys(aws_lambda_function.authorizer.environment[0].variables)) == sort(["COOKIE_DOMAIN", "HEADER_NAME", "KEY_PAIR_ID", "ORIGIN_VERIFY_PARAM", "ORIGIN_VERIFY_VERSION"])
    error_message = "With the default cookie_scope the authorizer environment must hold only the five base keys."
  }

  assert {
    condition     = aws_lambda_function.login.environment[0].variables.COOKIE_DOMAIN == "staging.example.com"
    error_message = "Domain scope keeps COOKIE_DOMAIN as the Domain attribute the login Lambda sets."
  }

  assert {
    condition     = output.cookie_scope == "domain" && jsonencode(output.signed_policy_resources) == jsonencode(["https://*staging.example.com/*"])
    error_message = "Domain scope signs the one wildcard policy every earlier release signed."
  }
}

run "host_scope_signs_one_policy_per_gated_host_and_tells_both_lambdas" {
  command = apply

  variables {
    cookie_scope     = "host"
    additional_hosts = ["staging.example.com"]
  }

  assert {
    condition     = aws_lambda_function.login.environment[0].variables.COOKIE_SCOPE == "host"
    error_message = "The login Lambda must be told to drop the Domain attribute and sign for the viewer host."
  }

  assert {
    condition     = aws_lambda_function.authorizer.environment[0].variables.COOKIE_RESOURCES == "https://www.staging.example.com/*,https://staging.example.com/*"
    error_message = "The authorizer must accept exactly one per-host policy for site_host and each additional host, in that order."
  }

  assert {
    condition     = jsonencode(output.signed_policy_resources) == jsonencode(["https://www.staging.example.com/*", "https://staging.example.com/*"])
    error_message = "signed_policy_resources must list the per-host resources so an e2e minter signs one the authorizer accepts."
  }

  assert {
    condition     = output.cookie_scope == "host"
    error_message = "cookie_scope must be echoed so a cookie minter omits the Domain attribute."
  }
}

run "an_unknown_cookie_scope_is_rejected" {
  command = plan

  variables {
    cookie_scope = "subdomain"
  }

  expect_failures = [var.cookie_scope]
}

run "an_existing_domain_scoped_gate" {
  command = apply
}

run "switching_to_host_scope_keeps_the_signing_key_and_key_group" {
  command = plan

  variables {
    cookie_scope = "host"
  }

  assert {
    condition     = output.signing_key_pair_id == run.an_existing_domain_scoped_gate.signing_key_pair_id
    error_message = "Opting into host scope must not replace the CloudFront public key: the key pair id would change for every consumer."
  }

  assert {
    condition     = output.key_group_id == run.an_existing_domain_scoped_gate.key_group_id
    error_message = "Opting into host scope must not replace the key group."
  }

  assert {
    condition     = output.viewer_request_function_arn == run.an_existing_domain_scoped_gate.viewer_request_function_arn
    error_message = "Opting into host scope must not replace the viewer-request function."
  }
}
