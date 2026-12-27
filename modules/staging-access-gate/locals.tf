locals {
  auth_path_pattern = "${var.auth_path_prefix}*"
  api_path_pattern  = "${var.api_path_prefix}*"

  session_required_path = "${var.auth_path_prefix}session-required"

  all_hosts = distinct(concat([var.site_host], var.additional_hosts))

  host_scoped_cookies = var.cookie_scope == "host"

  signed_policy_resources = local.host_scoped_cookies ? [for h in local.all_hosts : "https://${h}/*"] : ["https://*${var.cookie_domain}/*"]

  callback_urls = [for h in local.all_hosts : "https://${h}${var.auth_path_prefix}callback"]
  logout_urls   = [for h in local.all_hosts : "https://${h}${var.auth_path_prefix}logged-out"]

  region = data.aws_region.current.region

  hosted_ui_domain = "https://${aws_cognito_user_pool_domain.this.domain}.auth.${local.region}.amazoncognito.com"

  ssm_prefix = "/${var.name}/access-gate"

  signing_key_parameter_name = "${local.ssm_prefix}/signing-private-key"
  signing_key_parameter_arn  = "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${data.aws_caller_identity.current.account_id}:parameter${local.signing_key_parameter_name}"

  signing_public_key_pem = jsondecode(aws_lambda_invocation.keygen.result).public_key_pem

  login_permission_source_arn = coalesce(var.cloudfront_distribution_arn, "arn:${data.aws_partition.current.partition}:cloudfront::${data.aws_caller_identity.current.account_id}:distribution/*")

  allowed_usernames = toset([for e in var.allowed_emails : lower(e)])

  login_origin_domain_name = trimsuffix(trimprefix(aws_lambda_function_url.login.function_url, "https://"), "/")

  cache_policy_caching_disabled                = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  origin_request_policy_all_viewer_except_host = "b689b0a8-53d0-40ab-baf2-68738e2966ac"

  default_app_handler = "function appHandler(event) { return event.request; }"

  http_api_attached = var.http_api_attached != null ? var.http_api_attached : var.http_api_id != null

  identity_jwt_enabled = var.identity_jwt != null && length(var.identity_jwt_route_keys) > 0

  identity_jwt_route_keys = sort(var.identity_jwt_route_keys)

  identity_jwt_environment = local.identity_jwt_enabled ? {
    IDENTITY_ISSUER   = var.identity_jwt.issuer
    IDENTITY_AUDIENCE = var.identity_jwt.audience

    IDENTITY_JWKS_URL = coalesce(var.identity_jwt.jwks_url, "${var.identity_jwt.issuer}/.well-known/jwks.json")

    IDENTITY_JWKS_TTL_SECONDS   = tostring(coalesce(var.identity_jwt.jwks_ttl_seconds, 300))
    IDENTITY_CLOCK_SKEW_SECONDS = tostring(coalesce(var.identity_jwt.clock_skew_seconds, 60))
  } : {}

  authorizer_environment = merge({
    HEADER_NAME           = lower(var.origin_verify_header_name)
    ORIGIN_VERIFY_PARAM   = aws_ssm_parameter.origin_verify.name
    ORIGIN_VERIFY_VERSION = tostring(var.origin_verify_version)
    COOKIE_DOMAIN         = var.cookie_domain
    KEY_PAIR_ID           = aws_cloudfront_public_key.signing.id
    },
    local.host_scoped_cookies ? { COOKIE_RESOURCES = join(",", local.signed_policy_resources) } : {},
    local.identity_jwt_environment,
  )

  identity_api_key_prefixes = var.identity_jwt != null ? [
    for p in coalesce(var.identity_jwt.api_key_prefixes, []) : trimspace(p) if trimspace(p) != ""
  ] : []

  identity_signing_public_keys = local.identity_jwt_enabled ? [
    for k in coalesce(var.identity_jwt.signing_public_keys, []) : trimspace(k)
  ] : []

  identity_jwks_fetch_timeout_ms = var.identity_jwt != null ? coalesce(var.identity_jwt.jwks_fetch_timeout_ms, 4000) : 4000

  authorizer_timeout_seconds = 10

  identity_jwt_audiences = local.identity_jwt_enabled ? distinct([for a in coalesce(var.identity_jwt.audiences, [var.identity_jwt.audience]) : trimspace(a)]) : []

  identity_jwt_extra_audiences = local.identity_jwt_enabled ? [for a in local.identity_jwt_audiences : a if a != trimspace(var.identity_jwt.audience)] : []

  identity_jwt_config_json = jsonencode(merge(
    {
      route_keys              = local.identity_jwt_enabled ? local.identity_jwt_route_keys : []
      signing_public_key_pem  = local.signing_public_key_pem
      anonymous_path_prefixes = local.identity_anonymous_path_prefixes
      api_key_prefixes        = local.identity_api_key_prefixes
      jwks_fetch_timeout_ms   = local.identity_jwks_fetch_timeout_ms
    },
    length(local.identity_jwt_extra_audiences) > 0 ? { audiences = local.identity_jwt_audiences } : {},
    length(local.identity_signing_public_keys) > 0 ? { public_keys = local.identity_signing_public_keys } : {},
  ))

  identity_anonymous_path_prefixes = var.identity_anonymous_path_prefixes != null ? var.identity_anonymous_path_prefixes : (
    local.identity_jwt_enabled ? ["${local.identity_issuer_path}/.well-known/"] : []
  )

  identity_issuer_host_and_path = local.identity_jwt_enabled ? trimprefix(var.identity_jwt.issuer, "https://") : ""
  identity_issuer_path_segments = compact(slice(
    split("/", local.identity_issuer_host_and_path),
    1,
    length(split("/", local.identity_issuer_host_and_path)),
  ))
  identity_issuer_path = length(local.identity_issuer_path_segments) > 0 ? "/${join("/", local.identity_issuer_path_segments)}" : ""
}

data "aws_region" "current" {}

data "aws_caller_identity" "current" {}

locals {
  ci_reader_parameter_arns = concat(
    contains(var.ci_reader_parameters, "origin_verify") ? [aws_ssm_parameter.origin_verify.arn] : [],
    contains(var.ci_reader_parameters, "signing_key") ? [local.signing_key_parameter_arn, aws_ssm_parameter.signing_key_pair_id.arn] : [],
  )

  ci_reader_policy_statements = [
    {
      sid       = "ReadGateParameters"
      actions   = ["ssm:GetParameter"]
      resources = local.ci_reader_parameter_arns
      condition = null
    },
    {
      sid       = "DecryptGateParameters"
      actions   = ["kms:Decrypt"]
      resources = [data.aws_kms_alias.ssm.target_key_arn]
      condition = {
        StringEquals = { "kms:ViaService" = ["ssm.${local.region}.amazonaws.com"] }
      }
    },
    {
      sid       = "ReadGateAuthorizerPackage"
      actions   = ["lambda:GetFunction"]
      resources = [aws_lambda_function.authorizer.arn]
      condition = null
    },
  ]

  spa_frontend_access_gate = {
    key_group_id                                           = aws_cloudfront_key_group.signing.id
    viewer_request_function_arn                            = aws_cloudfront_function.gate.arn
    login_origin_domain_name                               = local.login_origin_domain_name
    login_origin_access_control_id                         = aws_cloudfront_origin_access_control.login.id
    auth_path_pattern                                      = local.auth_path_pattern
    cache_policy_id_caching_disabled                       = local.cache_policy_caching_disabled
    origin_request_policy_id_all_viewer_except_host_header = local.origin_request_policy_all_viewer_except_host
    session_required_path                                  = local.session_required_path
    unsigned_document_routes                               = var.unsigned_document_routes
  }
}
