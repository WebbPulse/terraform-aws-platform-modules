locals {
  custom_domain = var.domain_name != null
  dns_record    = var.dns_record_enabled != null ? var.dns_record_enabled : local.custom_domain && var.zone_id != null

  access_log_group_name = coalesce(var.access_log_group_name, "/aws/apigateway/${var.name}")

  tags             = length(var.tags) > 0 ? var.tags : null
  domain_name_tags = length(merge(var.tags, var.domain_name_tags)) > 0 ? merge(var.tags, var.domain_name_tags) : null

  authorization_type = var.authorizer_id == null ? "NONE" : "CUSTOM"

  identity_jwt_enabled = var.identity_jwt != null

  identity_jwt_mode = local.identity_jwt_enabled ? coalesce(var.identity_jwt.mode, "native") : null

  identity_jwt_supplied = local.identity_jwt_enabled && var.identity_jwt.authorizer_id != null

  identity_backed_lambda_authorizers = sort([for k, a in var.lambda_authorizers : k if a.identity])

  identity_authorizer_wanted = length(local.identity_authorizer_route_keys) > 0 || length(local.identity_backed_lambda_authorizers) == 0

  identity_jwt_create = local.identity_jwt_enabled && !local.identity_jwt_supplied && local.identity_jwt_mode == "native" && local.identity_authorizer_wanted

  identity_lambda_create = local.identity_jwt_enabled && !local.identity_jwt_supplied && local.identity_jwt_mode == "lambda" && local.identity_authorizer_wanted

  identity_lambda_function_create = local.identity_lambda_create || (local.identity_jwt_enabled && length(local.identity_backed_lambda_authorizers) > 0)

  identity_jwt_any_create = local.identity_jwt_create || local.identity_lambda_create

  identity_jwt_name = local.identity_jwt_any_create ? coalesce(var.identity_jwt.name, "${var.name}-identity-jwt") : null

  identity_jwt_audiences = local.identity_jwt_create ? coalesce(var.identity_jwt.audiences, [var.identity_jwt.audience]) : null

  identity_jwt_identity_sources = local.identity_jwt_create ? coalesce(var.identity_jwt.identity_sources, ["$request.header.Authorization"]) : null

  identity_lambda_name = local.identity_lambda_function_create ? coalesce(var.identity_jwt.lambda_function_name, "${var.name}-identity-authorizer") : null

  identity_lambda_log_group_name = local.identity_lambda_function_create ? "/aws/lambda/${local.identity_lambda_name}" : null

  identity_lambda_timeout_seconds = 10

  identity_lambda_result_ttl_seconds = local.identity_lambda_create ? 0 : null

  identity_jwks_fetch_timeout_ms = local.identity_jwt_enabled ? coalesce(var.identity_jwt.jwks_fetch_timeout_ms, 4000) : 4000

  identity_api_key_prefixes = local.identity_jwt_enabled ? [
    for p in coalesce(var.identity_jwt.api_key_prefixes, []) : trimspace(p) if trimspace(p) != ""
  ] : []

  identity_signing_public_keys = local.identity_jwt_enabled ? [
    for k in coalesce(var.identity_jwt.signing_public_keys, []) : trimspace(k)
  ] : []

  identity_lambda_extra_audiences = local.identity_jwt_enabled ? [for a in coalesce(var.identity_jwt.audiences, []) : a if a != var.identity_jwt.audience] : []

  identity_lambda_config_json = jsonencode(merge(
    {
      route_keys            = local.identity_lambda_route_keys
      api_key_prefixes      = local.identity_api_key_prefixes
      jwks_fetch_timeout_ms = local.identity_jwks_fetch_timeout_ms
    },
    length(local.identity_lambda_extra_audiences) > 0 ? { audiences = var.identity_jwt.audiences } : {},
    length(local.identity_signing_public_keys) > 0 ? { public_keys = local.identity_signing_public_keys } : {},
  ))

  identity_lambda_environment = local.identity_lambda_function_create ? {
    IDENTITY_ISSUER   = var.identity_jwt.issuer
    IDENTITY_AUDIENCE = var.identity_jwt.audience

    IDENTITY_JWKS_URL = coalesce(var.identity_jwt.jwks_url, "${var.identity_jwt.issuer}/.well-known/jwks.json")

    IDENTITY_JWKS_TTL_SECONDS   = tostring(coalesce(var.identity_jwt.jwks_ttl_seconds, 300))
    IDENTITY_CLOCK_SKEW_SECONDS = tostring(coalesce(var.identity_jwt.clock_skew_seconds, 60))
  } : {}

  identity_jwt_route_keys = sort([
    for k, r in var.routes : k if coalesce(r.require_identity_jwt, false)
  ])

  default_route = var.default_integration == null ? {} : {
    "$default" = {
      integration          = var.default_integration
      authorization_type   = null
      authorizer_id        = null
      authorization_scopes = null
      require_identity_jwt = false
      authorizer           = null
    }
  }

  all_routes = merge(local.default_route, var.routes)

  identity_route_authorization_type = local.identity_jwt_mode == "lambda" ? "CUSTOM" : "JWT"

  route_authorizer_type = {
    for k, r in local.all_routes : k =>
    r.authorizer == null ? null : (
      r.authorizer == "NONE" ? "NONE" : (r.authorizer == "identity_jwt" ? local.identity_route_authorization_type : "CUSTOM")
    )
  }

  route_identity_type = {
    for k, r in local.all_routes : k =>
    coalesce(r.require_identity_jwt, false) && local.identity_jwt_enabled ? local.identity_route_authorization_type : null
  }

  resolved_routes = {
    for k, r in local.all_routes : k => {
      integration = r.integration
      authorization_type = coalesce(
        r.authorization_type,
        local.route_authorizer_type[k],
        local.route_identity_type[k],
        local.authorization_type,
      )
      authorizer_id = r.authorizer == null && contains(["CUSTOM", "JWT"], coalesce(r.authorization_type, local.route_identity_type[k], local.authorization_type)) ? (
        r.authorizer_id != null ? r.authorizer_id : var.authorizer_id
      ) : null
      authorization_scopes = r.authorization_scopes
      require_identity_jwt = coalesce(r.require_identity_jwt, false)
      lambda_authorizer    = contains(keys(var.lambda_authorizers), coalesce(r.authorizer, "NONE")) ? r.authorizer : null
      identity_route       = local.identity_jwt_enabled && (coalesce(r.require_identity_jwt, false) || r.authorizer == "identity_jwt")
      identity_address     = var.stable_identity_jwt_route_addresses && coalesce(r.require_identity_jwt, false)
    }
  }

  identity_jwt_protected_routes = {
    for k, r in local.resolved_routes : k => r
    if r.identity_route || r.identity_address
  }

  resolved_open_routes = {
    for k, r in local.resolved_routes : k => r
    if !r.identity_route && !r.identity_address
  }

  identity_authorizer_route_keys = sort([
    for k, r in local.resolved_routes : k
    if r.identity_route && r.lambda_authorizer == null
  ])

  identity_lambda_route_keys = sort(distinct(concat(
    local.identity_jwt_mode == "lambda" ? concat(
      local.identity_jwt_route_keys,
      [for k, r in var.routes : k if r.authorizer == "identity_jwt"],
    ) : [],
    [for k, r in local.resolved_routes : k if contains(local.identity_backed_lambda_authorizers, coalesce(r.lambda_authorizer, "-"))],
  )))

  lambda_authorizer_route_keys = {
    for name, _ in var.lambda_authorizers : name => sort([
      for k, r in local.resolved_routes : k if r.lambda_authorizer == name
    ])
  }

  cached_lambda_authorizers_without_cors = var.cors_configuration != null ? [] : sort([
    for k, a in var.lambda_authorizers : k if length(coalesce(a.identity_sources, [])) > 0
  ])

  resolved_integrations = {
    for k, i in var.integrations : k => {
      lambda_function_name   = i.lambda_function_name
      lambda_invoke_arn      = i.lambda_invoke_arn
      payload_format_version = coalesce(i.payload_format_version, var.payload_format_version)
      timeout_milliseconds   = i.timeout_milliseconds
      lambda_qualifier       = i.lambda_qualifier
      statement_id = coalesce(
        i.lambda_permission_statement_id,
        length(var.integrations) == 1 || k == var.default_integration ? var.lambda_permission_statement_id : "${var.lambda_permission_statement_id}-${k}",
      )
    }
  }

  resolved_route_settings = {
    for k, s in var.route_settings : k => {
      throttling_burst_limit   = s.throttling_burst_limit != null ? s.throttling_burst_limit : var.throttling_burst_limit
      throttling_rate_limit    = s.throttling_rate_limit != null ? s.throttling_rate_limit : var.throttling_rate_limit
      detailed_metrics_enabled = s.detailed_metrics_enabled != null ? s.detailed_metrics_enabled : var.detailed_metrics_enabled
    }
  }

  unknown_route_settings = [
    for k, _ in var.route_settings : k
    if !contains(keys(local.all_routes), k)
  ]

  unused_integrations = [
    for k, _ in var.integrations : k
    if !contains([for _, r in local.all_routes : r.integration], k)
  ]

  api_url = local.custom_domain ? "https://${var.domain_name}" : aws_apigatewayv2_api.this.api_endpoint
}

check "route_settings_name_real_routes" {
  assert {
    condition     = length(local.unknown_route_settings) == 0
    error_message = "These route_settings keys name no route on this API, so the settings would apply to nothing: ${join(", ", local.unknown_route_settings)}."
  }
}

check "lambda_authorizers_with_identity_sources_have_cors" {
  assert {
    condition     = length(local.cached_lambda_authorizers_without_cors) == 0
    error_message = "These lambda_authorizers declare identity_sources but cors_configuration is null: ${join(", ", local.cached_lambda_authorizers_without_cors)}. A CORS preflight carries no Authorization header, so API Gateway answers it 401 without invoking the authorizer. Set cors_configuration so API Gateway answers preflights itself, or ignore this for an API no browser calls."
  }
}

check "every_integration_is_routed" {
  assert {
    condition     = length(local.unused_integrations) == 0
    error_message = "These integrations have no route and no $default, so nothing can reach them: ${join(", ", local.unused_integrations)}. Give each one a routes entry or make it the default_integration."
  }
}

locals {
  e2e_reader_policy_statements = [
    {
      sid       = "E2EReadGatewayRoutes"
      actions   = ["apigateway:GET"]
      resources = [aws_apigatewayv2_api.this.arn, "${aws_apigatewayv2_api.this.arn}/*"]
    },
    {
      sid       = "E2EReadAccessLog"
      actions   = ["logs:FilterLogEvents"]
      resources = [aws_cloudwatch_log_group.access.arn, "${aws_cloudwatch_log_group.access.arn}:*"]
    },
  ]
}
