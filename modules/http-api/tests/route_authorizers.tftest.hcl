mock_provider "aws" {
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      execution_arn = "arn:aws:execute-api:us-west-2:123456789012:abc123"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/mock"
    }
  }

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
}

mock_provider "archive" {}

variables {
  name = "example-test-api"

  integrations = {
    legacy = {
      lambda_function_name = "example-test-legacy"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-legacy/invocations"
    }
    identity = {
      lambda_function_name = "example-test-identity"
      lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-identity/invocations"
    }
  }

  default_integration = "legacy"

  cors_configuration = {
    allow_origins = ["https://app.example.com"]
    allow_headers = ["Authorization", "Content-Type"]
  }

  identity_jwt = {
    issuer           = "https://api.example.com/api/auth"
    audience         = "example-production-api"
    api_key_prefixes = ["wpk_"]
  }

  lambda_authorizers = {
    api_key = {
      identity           = true
      result_ttl_seconds = 300
      identity_sources   = ["$request.header.Authorization"]
    }
  }

  routes = {
    "POST /api/auth/login" = { integration = "identity", authorization_type = "NONE" }
    "GET /api/auth/me"     = { integration = "identity", require_identity_jwt = true }
    "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true, authorizer = "api_key" }
    "GET /api/health"      = { integration = "legacy", authorizer = "NONE" }
  }
}

run "nothing_is_added_without_lambda_authorizers" {
  command = plan

  variables {
    lambda_authorizers = {}
    identity_jwt = {
      issuer   = "https://api.example.com/api/auth"
      audience = "example-production-api"
    }
    routes = {
      "GET /api/auth/me"     = { integration = "identity", require_identity_jwt = true }
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true }
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.lambda) == 0 && length(aws_lambda_permission.lambda_authorizer) == 0
    error_message = "An empty lambda_authorizers must create no named authorizer and no permission."
  }

  assert {
    condition     = length(aws_lambda_function.identity_lambda) == 0
    error_message = "Native mode without an identity lambda_authorizers entry must build no authorizer function."
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.identity_jwt) == 1
    error_message = "Native mode must still create the native JWT authorizer."
  }

  assert {
    condition     = alltrue([for k in ["GET /api/auth/me", "ANY /api/v1/{proxy+}"] : aws_apigatewayv2_route.identity_jwt[k].authorization_type == "JWT"])
    error_message = "Marked routes must stay JWT when no route selects a named authorizer."
  }
}

run "uncached_lambda_mode_is_unchanged" {
  command = plan

  variables {
    lambda_authorizers = {}
    identity_jwt = {
      issuer           = "https://api.example.com/api/auth"
      audience         = "example-production-api"
      mode             = "lambda"
      api_key_prefixes = ["wpk_"]
    }
    routes = {
      "GET /api/auth/me"     = { integration = "identity", require_identity_jwt = true }
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true }
    }
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.identity_lambda[0].authorizer_result_ttl_in_seconds == 0
    error_message = "The lambda mode authorizer must stay uncached."
  }

  assert {
    condition     = try(length(aws_apigatewayv2_authorizer.identity_lambda[0].identity_sources), 0) == 0
    error_message = "The lambda mode authorizer must still declare no identity source."
  }

  assert {
    condition     = jsondecode(one([for s in data.archive_file.identity_lambda[0].source : s.content if s.filename == "identity_jwt_config.json"])).route_keys == ["ANY /api/v1/{proxy+}", "GET /api/auth/me"]
    error_message = "The lambda mode function must package exactly the marked route keys, as before."
  }
}

run "api_key_routes_use_a_cached_lambda_while_jwt_routes_stay_native" {
  command = plan

  assert {
    condition     = length(aws_apigatewayv2_authorizer.identity_jwt) == 1 && length(aws_apigatewayv2_authorizer.identity_lambda) == 0
    error_message = "Native mode must keep the native JWT authorizer and create no uncached lambda mode authorizer."
  }

  assert {
    condition     = length(aws_lambda_function.identity_lambda) == 1
    error_message = "An identity lambda_authorizers entry must build the identity authorizer function in native mode."
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.lambda["api_key"].authorizer_type == "REQUEST"
    error_message = "A named Lambda authorizer must be a REQUEST authorizer."
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.lambda["api_key"].authorizer_result_ttl_in_seconds == 300
    error_message = "The named authorizer must cache for result_ttl_seconds."
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.lambda["api_key"].identity_sources) == 1 && contains(aws_apigatewayv2_authorizer.lambda["api_key"].identity_sources, "$request.header.Authorization")
    error_message = "The named authorizer's cache must be keyed on the Authorization header."
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.lambda["api_key"].name == "example-test-api-api_key"
    error_message = "The named authorizer must default its name to <name>-<key>."
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.lambda["api_key"].enable_simple_responses && aws_apigatewayv2_authorizer.lambda["api_key"].authorizer_payload_format_version == "2.0"
    error_message = "The identity function answers simple responses on payload 2.0."
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"].authorization_type == "JWT"
    error_message = "A marked route with no authorizer selection must stay on the native JWT authorizer."
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["ANY /api/v1/{proxy+}"].authorization_type == "CUSTOM"
    error_message = "A marked route that selects a named Lambda authorizer must become CUSTOM and keep its address."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/health"].authorization_type == "NONE" && aws_apigatewayv2_route.this["GET /api/health"].authorizer_id == null
    error_message = "authorizer = \"NONE\" must open the route with no authorizer id."
  }

  assert {
    condition     = jsondecode(one([for s in data.archive_file.identity_lambda[0].source : s.content if s.filename == "identity_jwt_config.json"])).route_keys == ["ANY /api/v1/{proxy+}"]
    error_message = "The identity function must package exactly the routes attached to its named authorizer."
  }

  assert {
    condition     = jsondecode(one([for s in data.archive_file.identity_lambda[0].source : s.content if s.filename == "identity_jwt_config.json"])).api_key_prefixes == ["wpk_"]
    error_message = "api_key_prefixes must reach the identity function in native mode when an identity lambda_authorizers entry uses it."
  }

  assert {
    condition = (
      output.route_authorizers["$default"] == "NONE" &&
      output.route_authorizers["POST /api/auth/login"] == "NONE" &&
      output.route_authorizers["GET /api/auth/me"] == "identity_jwt" &&
      output.route_authorizers["ANY /api/v1/{proxy+}"] == "api_key" &&
      output.route_authorizers["GET /api/health"] == "NONE" &&
      length(output.route_authorizers) == 5
    )
    error_message = "route_authorizers must show the per-route split."
  }

  assert {
    condition     = output.identity_jwt_route_keys == tolist(["ANY /api/v1/{proxy+}", "GET /api/auth/me"])
    error_message = "identity_jwt_route_keys, the staging wiring, must still list every marked route whatever authorizer it selects."
  }

  assert {
    condition     = aws_lambda_permission.lambda_authorizer["api_key"].statement_id == "AllowHttpApiAuthorizerInvoke-api_key"
    error_message = "Each named authorizer gets its own invoke permission."
  }
}

run "routes_carry_the_named_authorizer_id" {
  command = apply

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["ANY /api/v1/{proxy+}"].authorizer_id == aws_apigatewayv2_authorizer.lambda["api_key"].id
    error_message = "A route selecting a named authorizer must carry that authorizer's id."
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"].authorizer_id == aws_apigatewayv2_authorizer.identity_jwt[0].id
    error_message = "A JWT route must carry the native authorizer's id."
  }

  assert {
    condition     = aws_lambda_permission.lambda_authorizer["api_key"].function_name == aws_lambda_function.identity_lambda[0].function_name
    error_message = "The identity entry's permission must target the identity function."
  }

  assert {
    condition     = endswith(aws_lambda_permission.lambda_authorizer["api_key"].source_arn, "/authorizers/${aws_apigatewayv2_authorizer.lambda["api_key"].id}")
    error_message = "The permission must be scoped to its own authorizer."
  }

  assert {
    condition     = length(output.lambda_authorizer_ids) == 1 && output.lambda_authorizer_ids["api_key"] == aws_apigatewayv2_authorizer.lambda["api_key"].id
    error_message = "lambda_authorizer_ids must map each name to its authorizer id."
  }
}

run "every_marked_route_on_a_named_authorizer_creates_no_native_one" {
  command = plan

  variables {
    routes = {
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true, authorizer = "api_key" }
      "GET /api/auth/me"     = { integration = "identity", authorizer = "api_key" }
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.identity_jwt) == 0
    error_message = "A native authorizer no route uses must not be created."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/auth/me"].authorization_type == "CUSTOM"
    error_message = "An unmarked route can select a named authorizer too."
  }

  assert {
    condition     = output.identity_jwt_authorizer_id == null
    error_message = "identity_jwt_authorizer_id must be null when no identity authorizer exists."
  }
}

run "identity_jwt_selection_attaches_the_native_authorizer_without_marking" {
  command = plan

  variables {
    routes = {
      "GET /api/auth/me"     = { integration = "identity", authorizer = "identity_jwt", authorization_scopes = ["profile"] }
      "ANY /api/v1/{proxy+}" = { integration = "legacy", authorizer = "api_key" }
    }
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"].authorization_type == "JWT"
    error_message = "authorizer = \"identity_jwt\" must attach the native JWT authorizer."
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"].authorization_scopes) == 1 && contains(aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"].authorization_scopes, "profile")
    error_message = "Scopes must pass through on an identity_jwt selection."
  }
}

run "lambda_mode_packages_both_its_own_and_the_named_routes" {
  command = plan

  variables {
    identity_jwt = {
      issuer           = "https://api.example.com/api/auth"
      audience         = "example-production-api"
      mode             = "lambda"
      api_key_prefixes = ["wpk_"]
    }
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.identity_lambda) == 1 && length(aws_lambda_function.identity_lambda) == 1
    error_message = "lambda mode and a named identity authorizer must share one function."
  }

  assert {
    condition     = jsondecode(one([for s in data.archive_file.identity_lambda[0].source : s.content if s.filename == "identity_jwt_config.json"])).route_keys == ["ANY /api/v1/{proxy+}", "GET /api/auth/me"]
    error_message = "The shared function must package the routes of both authorizers."
  }
}

run "an_external_uncached_authorizer_beside_the_gate" {
  command = plan

  variables {
    identity_jwt  = null
    authorizer_id = "gate123"
    lambda_authorizers = {
      partner = {
        lambda_function_name = "example-partner-authorizer"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-partner-authorizer/invocations"
      }
    }
    routes = {
      "POST /api/partner" = { integration = "legacy", authorizer = "partner" }
      "GET /api/other"    = { integration = "identity" }
    }
  }

  assert {
    condition     = aws_apigatewayv2_authorizer.lambda["partner"].authorizer_result_ttl_in_seconds == 0 && length(aws_apigatewayv2_authorizer.lambda["partner"].identity_sources) == 0
    error_message = "A named authorizer is uncached with no identity source by default."
  }

  assert {
    condition     = aws_lambda_permission.lambda_authorizer["partner"].function_name == "example-partner-authorizer"
    error_message = "An external entry's permission must target its own function."
  }

  assert {
    condition     = length(aws_lambda_function.identity_lambda) == 0
    error_message = "An external entry must not build the identity function."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/other"].authorizer_id == "gate123"
    error_message = "Routes without a selection must still follow authorizer_id."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["POST /api/partner"].authorization_type == "CUSTOM"
    error_message = "A route selecting the external authorizer must be CUSTOM."
  }
}

run "a_cached_authorizer_without_identity_sources_is_refused" {
  command = plan

  variables {
    lambda_authorizers = {
      api_key = { identity = true, result_ttl_seconds = 300 }
    }
  }

  expect_failures = [var.lambda_authorizers]
}

run "a_ttl_above_3600_is_refused" {
  command = plan

  variables {
    lambda_authorizers = {
      api_key = { identity = true, result_ttl_seconds = 3601, identity_sources = ["$request.header.Authorization"] }
    }
  }

  expect_failures = [var.lambda_authorizers]
}

run "an_entry_with_both_identity_and_a_function_is_refused" {
  command = plan

  variables {
    lambda_authorizers = {
      api_key = {
        identity             = true
        lambda_function_name = "example-partner-authorizer"
        lambda_invoke_arn    = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-partner-authorizer/invocations"
      }
    }
  }

  expect_failures = [var.lambda_authorizers]
}

run "a_reserved_authorizer_name_is_refused" {
  command = plan

  variables {
    lambda_authorizers = {
      identity_jwt = { identity = true }
    }
    routes = {
      "GET /api/auth/me" = { integration = "identity", require_identity_jwt = true }
    }
  }

  expect_failures = [var.lambda_authorizers]
}

run "a_route_naming_an_unknown_authorizer_is_refused" {
  command = plan

  variables {
    routes = {
      "GET /api/auth/me" = { integration = "identity", authorizer = "nope" }
    }
  }

  expect_failures = [var.routes]
}

run "a_route_mixing_authorizer_and_authorization_type_is_refused" {
  command = plan

  variables {
    routes = {
      "ANY /api/v1/{proxy+}" = { integration = "legacy", authorizer = "api_key", authorization_type = "CUSTOM" }
    }
  }

  expect_failures = [var.routes]
}

run "a_marked_route_opened_with_authorizer_none_is_refused" {
  command = plan

  variables {
    routes = {
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true, authorizer = "NONE" }
    }
  }

  expect_failures = [var.routes]
}

run "identity_jwt_selection_without_identity_jwt_is_refused" {
  command = plan

  variables {
    identity_jwt       = null
    lambda_authorizers = {}
    routes = {
      "GET /api/auth/me" = { integration = "identity", authorizer = "identity_jwt" }
    }
  }

  expect_failures = [var.routes]
}

run "an_identity_entry_without_identity_jwt_is_refused" {
  command = plan

  variables {
    identity_jwt = null
    routes = {
      "ANY /api/v1/{proxy+}" = { integration = "legacy", authorizer = "api_key" }
      "POST /api/auth/login" = { integration = "identity" }
    }
  }

  expect_failures = [aws_apigatewayv2_authorizer.lambda]
}

run "an_authorizer_no_route_selects_is_refused" {
  command = plan

  variables {
    routes = {
      "GET /api/auth/me" = { integration = "identity", require_identity_jwt = true }
    }
  }

  expect_failures = [aws_apigatewayv2_authorizer.lambda]
}

run "identity_sources_without_cors_warn" {
  command = plan

  variables {
    cors_configuration = null
  }

  expect_failures = [check.lambda_authorizers_with_identity_sources_have_cors]
}

run "api_key_prefixes_in_native_mode_without_an_identity_entry_are_still_refused" {
  command = plan

  variables {
    lambda_authorizers = {}
    routes = {
      "GET /api/auth/me" = { integration = "identity", require_identity_jwt = true }
    }
  }

  expect_failures = [var.identity_jwt]
}

run "shared_integration_mix_in_staging_shape_keeps_identity_jwt_route_keys" {
  command = plan

  variables {
    identity_jwt       = null
    lambda_authorizers = {}
    authorizer_id      = "gate123"
    routes = {
      "GET /api/custom"      = { integration = "legacy", authorization_type = "CUSTOM", authorizer_id = "other456" }
      "GET /api/open"        = { integration = "legacy", authorization_type = "NONE" }
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true }
      "GET /api/v1/me"       = { integration = "legacy", require_identity_jwt = true }
      "POST /api/auth/login" = { integration = "identity" }
    }
  }

  assert {
    condition     = output.identity_jwt_route_keys == tolist(["ANY /api/v1/{proxy+}", "GET /api/v1/me"])
    error_message = "identity_jwt_route_keys must be the sorted list of marked route keys and nothing else."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/custom"].authorization_type == "CUSTOM" && aws_apigatewayv2_route.this["GET /api/custom"].authorizer_id == "other456"
    error_message = "A per-route CUSTOM override must keep its own authorizer on the shared integration."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/open"].authorization_type == "NONE" && aws_apigatewayv2_route.this["GET /api/open"].authorizer_id == null
    error_message = "A per-route NONE must stay open on the shared integration."
  }

  assert {
    condition     = alltrue([for k in ["ANY /api/v1/{proxy+}", "GET /api/v1/me"] : aws_apigatewayv2_route.this[k].authorization_type == "CUSTOM" && aws_apigatewayv2_route.this[k].authorizer_id == "gate123"])
    error_message = "In staging shape a marked route must stay on the gate authorizer."
  }

  assert {
    condition     = length(aws_apigatewayv2_route.identity_jwt) == 0
    error_message = "Without identity_jwt no route may move to the identity route resource."
  }
}

run "shared_integration_mix_with_named_authorizers_keeps_identity_jwt_route_keys" {
  command = plan

  variables {
    routes = {
      "GET /api/custom"      = { integration = "legacy", authorization_type = "CUSTOM", authorizer_id = "other456" }
      "GET /api/open"        = { integration = "legacy", authorization_type = "NONE" }
      "GET /api/v1/me"       = { integration = "legacy", require_identity_jwt = true }
      "ANY /api/v1/{proxy+}" = { integration = "legacy", require_identity_jwt = true, authorizer = "api_key" }
      "GET /api/v2/me"       = { integration = "legacy", authorizer = "identity_jwt" }
      "GET /api/v2/keys"     = { integration = "legacy", authorizer = "api_key" }
      "POST /api/auth/login" = { integration = "identity" }
    }
  }

  assert {
    condition     = output.identity_jwt_route_keys == tolist(["ANY /api/v1/{proxy+}", "GET /api/v1/me"])
    error_message = "identity_jwt_route_keys must list only require_identity_jwt routes, whatever authorizer they or their neighbours select."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/custom"].authorization_type == "CUSTOM" && aws_apigatewayv2_route.this["GET /api/custom"].authorizer_id == "other456"
    error_message = "A per-route CUSTOM override must survive alongside named authorizers."
  }

  assert {
    condition     = aws_apigatewayv2_route.this["GET /api/open"].authorization_type == "NONE"
    error_message = "A per-route NONE must survive alongside named authorizers."
  }

  assert {
    condition     = aws_apigatewayv2_route.identity_jwt["GET /api/v1/me"].authorization_type == "JWT"
    error_message = "A marked route with no selection must stay native JWT."
  }

  assert {
    condition     = length(aws_apigatewayv2_integration.this) == 2
    error_message = "Per-route authorizers must not add integrations."
  }
}
