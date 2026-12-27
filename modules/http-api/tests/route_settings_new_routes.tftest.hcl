mock_provider "aws" {
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-west-2::/apis/abc123"
      execution_arn = "arn:aws:execute-api:us-west-2:123456789012:abc123"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-new-routes-api"
    }
  }
}

mock_provider "archive" {}

variables {
  name = "example-new-routes-api"

  integrations = {
    api = {
      lambda_function_name = "example-new-routes-api"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-new-routes-api/invocations"
    }
  }

  default_integration = "api"
}

run "stage_without_per_route_settings" {
  command = apply

  variables {
    routes = {
      "GET /v1/flags" = { integration = "api" }
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_stage.default.route_settings) == 0
    error_message = "No route_settings were given, so the stage should carry no per-route settings."
  }
}

run "new_routes_and_their_settings_in_one_apply" {
  command = apply

  variables {
    routes = {
      "GET /v1/flags"     = { integration = "api" }
      "GET /v1/config"    = { integration = "api", authorization_type = "NONE" }
      "POST /v1/evaluate" = { integration = "api", authorization_type = "NONE" }
    }

    route_settings = {
      "GET /v1/config"    = { throttling_rate_limit = 100, throttling_burst_limit = 200 }
      "POST /v1/evaluate" = { throttling_rate_limit = 100, throttling_burst_limit = 200 }
    }
  }

  assert {
    condition     = alltrue([for k in ["GET /v1/config", "POST /v1/evaluate"] : aws_apigatewayv2_route.this[k].route_key == k])
    error_message = "The new SDK routes were not created in the same apply as their settings."
  }

  assert {
    condition     = toset([for s in aws_apigatewayv2_stage.default.route_settings : s.route_key]) == toset([for k, r in aws_apigatewayv2_route.this : r.route_key if contains(["GET /v1/config", "POST /v1/evaluate"], k)])
    error_message = "The stage's per-route settings should name exactly the routes created in this apply."
  }

  assert {
    condition     = alltrue([for s in aws_apigatewayv2_stage.default.route_settings : s.throttling_rate_limit == 100 && s.throttling_burst_limit == 200])
    error_message = "The per-route throttles did not reach the stage."
  }
}
