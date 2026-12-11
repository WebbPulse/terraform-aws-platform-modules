mock_provider "aws" {
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-west-2::/apis/abc123"
      execution_arn = "arn:aws:execute-api:us-west-2:123456789012:abc123"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-e2e-api"
    }
  }
}

variables {
  name = "example-e2e-api"

  integrations = {
    legacy = {
      lambda_function_name = "example-e2e-legacy"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-e2e-legacy/invocations"
    }
  }

  default_integration = "legacy"
}

run "grants_route_reads_on_the_api_and_its_subresources" {
  command = apply

  assert {
    condition     = length(output.e2e_reader_policy_statements) == 2
    error_message = "e2e_reader_policy_statements must hold exactly the gateway and access log statements."
  }

  assert {
    condition     = output.e2e_reader_policy_statements[0].sid == "E2EReadGatewayRoutes"
    error_message = "The gateway statement must use sid E2EReadGatewayRoutes, the name the products already use."
  }

  assert {
    condition     = output.e2e_reader_policy_statements[0].actions == ["apigateway:GET"]
    error_message = "The gateway statement must grant apigateway:GET and nothing else."
  }

  assert {
    condition     = output.e2e_reader_policy_statements[0].resources == ["arn:aws:apigateway:us-west-2::/apis/abc123", "arn:aws:apigateway:us-west-2::/apis/abc123/*"]
    error_message = "The gateway statement must cover the API ARN and its /* subresources, the routes and authorizers the suite lists."
  }
}

run "grants_log_filtering_on_the_access_log_group_and_its_streams" {
  command = apply

  assert {
    condition     = output.e2e_reader_policy_statements[1].sid == "E2EReadAccessLog"
    error_message = "The access log statement must use sid E2EReadAccessLog, the name the products already use."
  }

  assert {
    condition     = output.e2e_reader_policy_statements[1].actions == ["logs:FilterLogEvents"]
    error_message = "The access log statement must grant logs:FilterLogEvents and nothing else."
  }

  assert {
    condition     = output.e2e_reader_policy_statements[1].resources == ["arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-e2e-api", "arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-e2e-api:*"]
    error_message = "The access log statement must cover the access log group ARN and its :* streams."
  }
}

run "follows_a_renamed_access_log_group" {
  command   = apply
  state_key = "renamed_access_log_group"

  variables {
    access_log_group_name = "/custom/example-e2e-access"
  }

  override_resource {
    target = aws_cloudwatch_log_group.access
    values = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/custom/example-e2e-access"
    }
  }

  assert {
    condition     = output.e2e_reader_policy_statements[1].resources == ["arn:aws:logs:us-west-2:123456789012:log-group:/custom/example-e2e-access", "arn:aws:logs:us-west-2:123456789012:log-group:/custom/example-e2e-access:*"]
    error_message = "The access log statement must follow the log group the module actually created, not a name rebuilt from var.name."
  }
}
