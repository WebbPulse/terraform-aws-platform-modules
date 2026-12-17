mock_provider "aws" {
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-west-2::/apis/abc123"
      execution_arn = "arn:aws:execute-api:us-west-2:123456789012:abc123"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-retarget-api"
    }
  }
}

mock_provider "archive" {}

variables {
  name = "example-retarget-api"
}

run "split_backends_before_consolidation" {
  command = apply

  variables {
    integrations = {
      legacy = {
        lambda_function_name = "example-retarget-legacy"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-retarget-legacy/invocations"
      }
      posts = {
        lambda_function_name = "example-retarget-posts"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-retarget-posts/invocations"
      }
    }

    default_integration = "legacy"

    routes = {
      "ANY /api/v1/posts"          = { integration = "posts" }
      "ANY /api/v1/posts/{proxy+}" = { integration = "posts" }
    }
  }

  assert {
    condition     = toset(keys(output.integration_ids)) == toset(["legacy", "posts"])
    error_message = "The split API must start with the legacy and posts integrations."
  }
}

run "consolidating_onto_a_new_integration_applies_in_one_run" {
  command = apply

  variables {
    integrations = {
      api = {
        lambda_function_name = "example-retarget-api"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-retarget-api/invocations"
      }
    }

    default_integration = "api"

    routes = {
      "ANY /api/v1/posts"          = { integration = "api" }
      "ANY /api/v1/posts/{proxy+}" = { integration = "api" }
    }
  }

  assert {
    condition     = keys(output.integration_ids) == ["api"]
    error_message = "The old integrations must be gone once every route has moved to the api integration."
  }

  assert {
    condition     = keys(output.lambda_permission_statement_ids) == ["api"]
    error_message = "The old invoke permissions must be gone once every route has moved to the api integration."
  }

  assert {
    condition = alltrue([
      for k, r in aws_apigatewayv2_route.this : r.target == "integrations/${output.integration_ids["api"]}"
    ])
    error_message = "Every route, $default included, must target the api integration after the move."
  }

  assert {
    condition     = length(aws_apigatewayv2_route.this) == 3
    error_message = "The move must keep both posts routes and $default."
  }
}

run "retargeting_one_route_keeps_the_other_backends" {
  command = apply

  variables {
    integrations = {
      api = {
        lambda_function_name = "example-retarget-api"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-retarget-api/invocations"
      }
      posts_v2 = {
        lambda_function_name = "example-retarget-posts-v2"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-retarget-posts-v2/invocations"
      }
    }

    default_integration = "api"

    routes = {
      "ANY /api/v1/posts"          = { integration = "posts_v2" }
      "ANY /api/v1/posts/{proxy+}" = { integration = "posts_v2" }
    }
  }

  assert {
    condition     = aws_apigatewayv2_route.this["ANY /api/v1/posts"].target == "integrations/${output.integration_ids["posts_v2"]}"
    error_message = "The posts route must target the new posts_v2 integration."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["$default"].target == "integrations/${output.integration_ids["api"]}"
    error_message = "$default must stay on the api integration."
  }

  assert {
    condition     = output.lambda_permission_statement_ids["posts_v2"] != output.lambda_permission_statement_ids["api"]
    error_message = "The new integration's invoke permission needs its own statement_id so it can coexist with the others."
  }
}
