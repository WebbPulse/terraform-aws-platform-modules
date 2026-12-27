output "api_id" {
  description = "Id of the HTTP API. Hand it to staging-access-gate as http_api_id."
  value       = aws_apigatewayv2_api.this.id
}

output "api_arn" {
  description = "ARN of the HTTP API."
  value       = aws_apigatewayv2_api.this.arn
}

output "execution_arn" {
  description = "Execution ARN of the API, the prefix of every route's invoke ARN."
  value       = aws_apigatewayv2_api.this.execution_arn
}

output "api_endpoint" {
  description = "Default execute-api endpoint, https://<api-id>.execute-api.<region>.amazonaws.com. Still reported when disable_execute_api_endpoint is true, but then it answers 403."
  value       = aws_apigatewayv2_api.this.api_endpoint
}

output "stage_id" {
  description = "Id of the $default stage."
  value       = aws_apigatewayv2_stage.default.id
}

output "stage_arn" {
  description = "ARN of the $default stage."
  value       = aws_apigatewayv2_stage.default.arn
}

output "integration_ids" {
  description = "Integration ids keyed by integrations key."
  value       = { for k, i in aws_apigatewayv2_integration.this : k => i.id }
}

output "default_integration_id" {
  description = "Id of the integration behind $default, null when default_integration is null or names no integration. The 1.x integration_id under its new name."
  value       = try(aws_apigatewayv2_integration.this[var.default_integration].id, null)
}

output "route_ids" {
  description = "Route ids keyed by route key, $default included. Both route resources are merged here, so a route's presence in this map does not change when it gains or loses require_identity_jwt or when stable_identity_jwt_route_addresses changes its address."
  value = merge(
    { for k, r in aws_apigatewayv2_route.this : k => r.id },
    { for k, r in aws_apigatewayv2_route.identity_jwt : k => r.id },
  )
}

output "route_integrations" {
  description = "Which integration serves each route key, so a consumer can assert the strangler split in a test or print it in a plan."
  value       = { for k, r in local.resolved_routes : k => r.integration }
}

output "lambda_permission_statement_ids" {
  description = "statement_id of each invoke permission, keyed by integrations key. Useful when adopting: the default_integration entry must match the statement id already in state."
  value       = { for k, p in aws_lambda_permission.this : k => p.statement_id }
}

output "access_log_group_name" {
  description = "Name of the access log group."
  value       = aws_cloudwatch_log_group.access.name
}

output "access_log_group_arn" {
  description = "ARN of the access log group."
  value       = aws_cloudwatch_log_group.access.arn
}

output "e2e_reader_policy_statements" {
  description = "IAM statements, in the github-actions-role policy_statements shape, that the shared webbpulse.e2e suite needs against this API: apigateway:GET on the API ARN and its /* subresources, for the gateway route coverage check (webbpulse.e2e.gateway reads the live routes and authorizers), and logs:FilterLogEvents on the access log group ARN and its :* streams, for the access log check (webbpulse.e2e.access_log reads which route key and integration served each probe). Sids are E2EReadGatewayRoutes and E2EReadAccessLog, so concat them into a policy that has no statements of those names. Role-agnostic: attach them to whichever role runs the e2e suite."
  value       = local.e2e_reader_policy_statements
}

output "domain_name" {
  description = "The custom hostname, null when none was configured."
  value       = var.domain_name
}

output "custom_domain_target_domain_name" {
  description = "Regional hostname API Gateway serves the custom domain from; the alias target for a DNS record. Null without a custom domain."
  value       = one(aws_apigatewayv2_domain_name.this[*].domain_name_configuration[0].target_domain_name)
}

output "custom_domain_hosted_zone_id" {
  description = "Route 53 hosted zone id of that regional hostname, for the alias record. Null without a custom domain."
  value       = one(aws_apigatewayv2_domain_name.this[*].domain_name_configuration[0].hosted_zone_id)
}

output "api_url" {
  description = "Origin the frontend and pipelines should use: https://<domain_name> with a custom domain, the execute-api endpoint otherwise."
  value       = local.api_url
}

output "identity_jwt_authorizer_id" {
  description = "Id of the authorizer the marked routes are behind, whether this module created it (native or lambda mode) or identity_jwt.authorizer_id supplied it. Null when identity_jwt is not set. Already attached to every route that sets require_identity_jwt, so a consumer needs this only to attach it to a route it creates outside the module."
  value = local.identity_jwt_enabled ? try(coalesce(
    var.identity_jwt.authorizer_id,
    one(aws_apigatewayv2_authorizer.identity_jwt[*].id),
    one(aws_apigatewayv2_authorizer.identity_lambda[*].id),
  ), null) : null
}

output "identity_jwt_authorizer_name" {
  description = "Name of the authorizer this module created, in either mode. Null when it was not created."
  value       = try(coalesce(one(aws_apigatewayv2_authorizer.identity_jwt[*].name), one(aws_apigatewayv2_authorizer.identity_lambda[*].name)), null)
}

output "identity_jwt_mode" {
  description = "Which admission the marked routes run under: native for API Gateway's own JWT authorizer, lambda for this module's REQUEST authorizer. Null when identity_jwt is not set."
  value       = local.identity_jwt_mode
}

output "identity_authorizer_function_name" {
  description = "Name of the identity Lambda authorizer function, null unless lambda mode or an identity lambda_authorizers entry built it. Read it to find the log group when a 401 needs explaining."
  value       = one(aws_lambda_function.identity_lambda[*].function_name)
}

output "identity_authorizer_function_arn" {
  description = "ARN of the identity Lambda authorizer function, null unless lambda mode or an identity lambda_authorizers entry built it."
  value       = one(aws_lambda_function.identity_lambda[*].arn)
}

output "identity_authorizer_log_group_name" {
  description = "Log group the identity Lambda authorizer writes its denial reasons to, null when the function was not built."
  value       = one(aws_cloudwatch_log_group.identity_lambda[*].name)
}

output "identity_api_key_prefixes" {
  description = "The bearer token prefixes passed through to the integration unverified, sorted as packaged. Empty in native mode, where API Gateway refuses any bearer that is not a JWT."
  value       = local.identity_api_key_prefixes
}

output "identity_jwt_route_keys" {
  description = "Every route key that sets require_identity_jwt, sorted. This is the staging wiring in one value: pass it to staging-access-gate's identity_jwt_route_keys and the gate's Lambda requires a valid access token on exactly these routes, because the route key in its event is the same string this module keys var.routes by. Empty when no route is marked."
  value       = local.identity_jwt_route_keys
}

output "route_identity_jwt_required" {
  description = "Whether each route key requires an identity token, $default included. The audit view: read it in a plan to see which paths are open and which are closed, without reading the routes map back."
  value       = { for k, r in local.resolved_routes : k => r.require_identity_jwt }
}

output "lambda_authorizer_ids" {
  description = "Id of each lambda_authorizers entry's REQUEST authorizer, keyed by its name. Empty when lambda_authorizers is empty."
  value       = { for k, a in aws_apigatewayv2_authorizer.lambda : k => a.id }
}

output "route_authorizers" {
  description = "Which named authorizer each route key resolved to: a lambda_authorizers key, \"identity_jwt\" for the identity authorizer, \"NONE\", or null where the route follows authorizer_id. The audit view of the per-route split."
  value = {
    for k, r in local.resolved_routes : k => (
      r.lambda_authorizer != null ? r.lambda_authorizer : (
        r.identity_route ? "identity_jwt" : (r.authorization_type == "NONE" ? "NONE" : null)
      )
    )
  }
}
