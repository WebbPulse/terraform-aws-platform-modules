resource "aws_apigatewayv2_authorizer" "lambda" {
  for_each = var.lambda_authorizers

  api_id                            = aws_apigatewayv2_api.this.id
  name                              = coalesce(each.value.name, "${var.name}-${each.key}")
  authorizer_type                   = "REQUEST"
  authorizer_uri                    = each.value.identity ? one(aws_lambda_function.identity_lambda[*].invoke_arn) : each.value.lambda_invoke_arn
  authorizer_payload_format_version = each.value.payload_format_version
  enable_simple_responses           = each.value.payload_format_version == "2.0" ? each.value.enable_simple_responses : null
  identity_sources                  = coalesce(each.value.identity_sources, [])
  authorizer_result_ttl_in_seconds  = each.value.result_ttl_seconds

  lifecycle {
    precondition {
      condition     = !each.value.identity || local.identity_jwt_enabled
      error_message = "lambda_authorizers entry \"${each.key}\" sets identity = true but identity_jwt is null: the identity function is built from its issuer, audience and api_key_prefixes."
    }

    precondition {
      condition     = length(local.lambda_authorizer_route_keys[each.key]) > 0
      error_message = "lambda_authorizers entry \"${each.key}\" is selected by no routes entry's authorizer, so it would be created and attached to nothing. Point a route at it, or remove it."
    }
  }
}

resource "aws_lambda_permission" "lambda_authorizer" {
  for_each = var.lambda_authorizers

  statement_id  = "AllowHttpApiAuthorizerInvoke-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = each.value.identity ? one(aws_lambda_function.identity_lambda[*].function_name) : each.value.lambda_function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.this.execution_arn}/authorizers/${aws_apigatewayv2_authorizer.lambda[each.key].id}"
}
