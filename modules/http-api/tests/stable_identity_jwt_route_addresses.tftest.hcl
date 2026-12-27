mock_provider "aws" {
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      arn           = "arn:aws:apigateway:us-west-2::/apis/abc123"
      execution_arn = "arn:aws:execute-api:us-west-2:123456789012:abc123"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/apigateway/example-stable-api"
    }
  }
}

mock_provider "archive" {}

variables {
  name = "example-stable-api"

  integrations = {
    api = {
      lambda_function_name = "example-stable-api"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-stable-api/invocations"
    }
  }

  default_integration = "api"
  authorizer_id       = "gate123"

  routes = {
    "GET /.well-known/jwks.json" = { integration = "api", authorization_type = "NONE" }
    "GET /api/auth/me"           = { integration = "api", require_identity_jwt = true }
    "ANY /api/v1/{proxy+}"       = { integration = "api", require_identity_jwt = true }
  }
}

run "flag_off_keeps_marked_routes_at_their_original_address" {
  command = plan

  assert {
    condition     = toset(keys(aws_apigatewayv2_route.this)) == toset(["$default", "GET /.well-known/jwks.json", "GET /api/auth/me", "ANY /api/v1/{proxy+}"])
    error_message = "With the flag unset and identity_jwt null, every route must stay at aws_apigatewayv2_route.this."
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity_jwt) == 0
    error_message = "With the flag unset and identity_jwt null, no route may sit at aws_apigatewayv2_route.identity_jwt."
  }
}

run "flag_off_with_identity_jwt_set_is_unchanged" {
  command = plan

  variables {
    authorizer_id = null
    identity_jwt = {
      issuer   = "https://api.example.com/api/auth"
      audience = "example-production-api"
    }
  }

  assert {
    condition     = toset(keys(aws_apigatewayv2_route.this)) == toset(["$default", "GET /.well-known/jwks.json"])
    error_message = "With the flag unset and identity_jwt set, only the unmarked routes belong at aws_apigatewayv2_route.this."
  }

  assert {
    condition     = toset(keys(aws_apigatewayv2_route.identity_jwt)) == toset(["GET /api/auth/me", "ANY /api/v1/{proxy+}"])
    error_message = "With the flag unset and identity_jwt set, the marked routes belong at aws_apigatewayv2_route.identity_jwt."
  }
}

run "flag_on_without_identity_jwt_keeps_the_gate_on_the_stable_address" {
  command = plan

  variables {
    stable_identity_jwt_route_addresses = true
  }

  assert {
    condition     = toset(keys(aws_apigatewayv2_route.identity_jwt)) == toset(["GET /api/auth/me", "ANY /api/v1/{proxy+}"])
    error_message = "With the flag on, exactly the marked routes must sit at aws_apigatewayv2_route.identity_jwt."
  }

  assert {
    condition     = toset(keys(aws_apigatewayv2_route.this)) == toset(["$default", "GET /.well-known/jwks.json"])
    error_message = "With the flag on, unmarked routes must stay at aws_apigatewayv2_route.this and marked ones must leave it."
  }

  assert {
    condition     = alltrue([for _, r in aws_apigatewayv2_route.identity_jwt : r.authorization_type == "CUSTOM" && r.authorizer_id == "gate123"])
    error_message = "With identity_jwt null, a marked route must stay CUSTOM behind the access gate's authorizer."
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.identity_jwt) == 0 && output.identity_jwt_authorizer_id == null
    error_message = "The flag must not create an identity authorizer."
  }

  assert {
    condition     = output.route_authorizers["GET /api/auth/me"] == null
    error_message = "route_authorizers must keep reporting that a gated route follows authorizer_id."
  }
}

run "flag_on_without_a_gate_plans_an_open_route_with_no_authorizer" {
  command = plan

  variables {
    authorizer_id                       = null
    stable_identity_jwt_route_addresses = true
  }

  assert {
    condition     = alltrue([for _, r in aws_apigatewayv2_route.identity_jwt : r.authorization_type == "NONE" && r.authorizer_id == null])
    error_message = "With neither a gate nor identity_jwt, a marked route must resolve to NONE with no authorizer id, as it does without the flag."
  }
}

run "flag_on_keeps_a_named_lambda_authorizer" {
  command = plan

  variables {
    stable_identity_jwt_route_addresses = true

    lambda_authorizers = {
      keys = {
        lambda_function_name = "example-stable-keys"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-stable-keys/invocations"
      }
    }

    routes = {
      "ANY /api/v1/{proxy+}" = { integration = "api", require_identity_jwt = true, authorizer = "keys" }
    }
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["ANY /api/v1/{proxy+}"].authorization_type == "CUSTOM"
    error_message = "A marked route that selects a named authorizer must stay CUSTOM at the stable address."
  }

  assert {
    condition     = output.route_authorizers["ANY /api/v1/{proxy+}"] == "keys"
    error_message = "A marked route must keep the named authorizer it selects."
  }
}

run "apply_with_the_flag_on_and_identity_jwt_null" {
  command = apply

  variables {
    stable_identity_jwt_route_addresses = true
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity_jwt) == 2
    error_message = "The marked routes were not created at the stable address."
  }
}

run "switching_identity_jwt_on_updates_the_same_routes_in_place" {
  command = apply

  variables {
    stable_identity_jwt_route_addresses = true
    authorizer_id                       = null
    identity_jwt = {
      issuer   = "https://api.example.com/api/auth"
      audience = "example-production-api"
    }
  }

  assert {
    condition     = output.route_ids == run.apply_with_the_flag_on_and_identity_jwt_null.route_ids
    error_message = "Switching identity_jwt on changed a route id, so a route was destroyed and created instead of updated in place."
  }

  assert {
    condition     = alltrue([for _, r in aws_apigatewayv2_route.identity_jwt : r.authorization_type == "JWT" && r.authorizer_id == aws_apigatewayv2_authorizer.identity_jwt[0].id])
    error_message = "After the switch, every marked route must be JWT behind the identity authorizer."
  }
}

run "switching_identity_jwt_off_updates_the_same_routes_in_place" {
  command = apply

  variables {
    stable_identity_jwt_route_addresses = true
  }

  assert {
    condition     = output.route_ids == run.apply_with_the_flag_on_and_identity_jwt_null.route_ids
    error_message = "Switching identity_jwt off changed a route id, so a route was destroyed and created instead of updated in place."
  }

  assert {
    condition     = alltrue([for _, r in aws_apigatewayv2_route.identity_jwt : r.authorization_type == "CUSTOM" && r.authorizer_id == "gate123"])
    error_message = "After switching off, every marked route must be back behind the access gate's authorizer."
  }
}
