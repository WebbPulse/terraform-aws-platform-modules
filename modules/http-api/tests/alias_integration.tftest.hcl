variables {
  name = "example-test-api"

  integrations = {
    legacy = {
      lambda_function_name = "example-test-api"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-api:live/invocations"
      lambda_qualifier     = "live"
    }
    posts = {
      lambda_function_name = "example-test-posts"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-posts/invocations"
    }
  }

  default_integration = "legacy"

  routes = {
    "ANY /api/v1/posts" = { integration = "posts" }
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

run "an_alias_integration_scopes_its_permission_to_the_alias" {
  command = plan

  assert {
    condition     = aws_lambda_permission.this["legacy"].qualifier == "live"
    error_message = "An integration with lambda_qualifier must put the qualifier on its invoke permission; a permission on the unqualified function does not cover an invoke of the alias."
  }

  assert {
    condition     = aws_apigatewayv2_integration.this["legacy"].integration_uri == "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-api:live/invocations"
    error_message = "The integration must target the alias's invoke ARN unchanged."
  }

  assert {
    condition     = aws_lambda_permission.this["posts"].qualifier == null
    error_message = "An integration without lambda_qualifier must keep the unqualified permission it has in state, or every existing consumer plans a replacement."
  }
}

run "a_qualifier_without_the_matching_invoke_arn_is_rejected" {
  command = plan

  variables {
    integrations = {
      legacy = {
        lambda_function_name = "example-test-api"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-api/invocations"
        lambda_qualifier     = "live"
      }
    }
    routes = {}
  }

  expect_failures = [var.integrations]
}
