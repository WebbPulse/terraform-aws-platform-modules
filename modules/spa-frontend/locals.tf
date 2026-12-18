locals {
  bucket_name                = coalesce(var.bucket_name, var.name)
  origin_access_control_name = coalesce(var.origin_access_control_name, var.name)

  custom_domain = length(var.aliases) > 0
  use_policies  = var.cache_mode == "policies"
  gate_enabled  = var.access_gate != null

  gate_api_proxy_enabled = local.gate_enabled && var.access_gate.api_origin_domain_name != null

  api_origin_enabled = var.api_origin != null

  managed_cache_policy_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  managed_origin_request_policy_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"

  default_behavior_trusted_key_groups = local.gate_enabled && !local.api_origin_enabled ? [var.access_gate.key_group_id] : null

  index_cache_mode   = coalesce(var.index_cache_mode, var.cache_mode)
  index_use_policies = local.index_cache_mode == "policies"

  index_cache_policy_id = (
    var.index_cache_policies != null ? var.index_cache_policies.cache_policy_id : var.cache_policy_id
  )
  index_origin_request_policy_id = (
    var.index_cache_policies != null ? var.index_cache_policies.origin_request_policy_id : var.origin_request_policy_id
  )
  index_response_headers_policy_id = try(
    coalesce(try(var.index_cache_policies.response_headers_policy_id, null), local.response_headers_policy_id),
    null,
  )

  security_headers_create = var.response_headers_policy_id == null && var.security_headers.enabled
  security_headers_name   = coalesce(var.security_headers.name, "${var.name}-security-headers")

  response_headers_policy_id = (
    var.response_headers_policy_id != null ? var.response_headers_policy_id :
    local.security_headers_create ? aws_cloudfront_response_headers_policy.security[0].id :
    null
  )

  csp_mode    = var.security_headers.content_security_policy.mode
  csp_sources = var.security_headers.content_security_policy

  content_security_policy = join("; ", compact([
    "default-src 'self'",
    join(" ", concat(["connect-src", "'self'"], local.csp_sources.connect_src)),
    join(" ", concat(["img-src", "'self'", "data:"], local.csp_sources.img_src)),
    join(" ", concat(["script-src", "'self'"], local.csp_sources.script_src)),
    join(" ", concat(["style-src", "'self'"], local.csp_sources.style_src_unsafe_inline ? ["'unsafe-inline'"] : [], local.csp_sources.style_src)),
    join(" ", concat(["font-src", "'self'", "data:"], local.csp_sources.font_src)),
    length(local.csp_sources.frame_src) > 0 ? join(" ", concat(["frame-src", "'self'"], local.csp_sources.frame_src)) : null,
    length(local.csp_sources.media_src) > 0 ? join(" ", concat(["media-src", "'self'"], local.csp_sources.media_src)) : null,
    length(local.csp_sources.worker_src) > 0 ? join(" ", concat(["worker-src", "'self'"], local.csp_sources.worker_src)) : null,
    "object-src 'none'",
    "base-uri 'self'",
    "form-action ${join(" ", concat(["'self'"], local.csp_sources.form_action))}",
    "frame-ancestors 'none'",
    local.csp_sources.report_uri != null ? "report-uri ${local.csp_sources.report_uri}" : null,
  ]))

  permissions_policy_denied_features = [
    "accelerometer",
    "bluetooth",
    "camera",
    "display-capture",
    "geolocation",
    "gyroscope",
    "hid",
    "idle-detection",
    "magnetometer",
    "microphone",
    "midi",
    "payment",
    "serial",
    "usb",
    "xr-spatial-tracking",
  ]

  permissions_policy_features = merge(
    { for feature in local.permissions_policy_denied_features : feature => [] },
    var.security_headers.permissions_policy.features,
  )

  permissions_policy = join(", ", [
    for feature in sort(keys(local.permissions_policy_features)) :
    "${feature}=(${join(" ", [
      for token in local.permissions_policy_features[feature] :
      contains(["self", "*", "src"], token) ? token : "\"${token}\""
    ])})"
  ])

  security_custom_headers = [
    for item in [
      { header = "Content-Security-Policy-Report-Only", value = local.content_security_policy, send = local.csp_mode == "report_only" },
      { header = "Permissions-Policy", value = local.permissions_policy, send = var.security_headers.permissions_policy.enabled },
      { header = "Cross-Origin-Opener-Policy", value = var.security_headers.cross_origin_opener_policy, send = var.security_headers.cross_origin_opener_policy != "off" },
      { header = "Cross-Origin-Resource-Policy", value = var.security_headers.cross_origin_resource_policy, send = var.security_headers.cross_origin_resource_policy != "off" },
      { header = "Cross-Origin-Embedder-Policy", value = var.security_headers.cross_origin_embedder_policy, send = var.security_headers.cross_origin_embedder_policy != "off" },
    ] : { header = item.header, value = item.value } if item.send
  ]

  viewer_request_function_arn = (
    local.gate_enabled ? var.access_gate.viewer_request_function_arn :
    var.viewer_request_function != null ? aws_cloudfront_function.viewer_request[0].arn :
    var.viewer_request_function_arn
  )

  spa_shell_path = "/${var.default_root_object}"

  gate_session_required_path = local.gate_enabled ? coalesce(
    var.access_gate.session_required_path,
    "${trimsuffix(var.access_gate.auth_path_pattern, "*")}session-required",
  ) : null

  not_found_page_enabled = var.not_found_page_path != null

  spa_fallback_error_codes = local.api_origin_enabled ? [] : [
    for c in var.spa_fallback_error_codes : c
    if !(local.gate_enabled && c == 403) && !(local.not_found_page_enabled && c == 404)
  ]

  gate_session_required_page_enabled = local.gate_enabled && !local.api_origin_enabled

  cloudfront_list_enabled = var.missing_objects_return_404 || local.gate_enabled || local.not_found_page_enabled || local.api_origin_enabled

  frontend_url = local.custom_domain ? "https://${var.aliases[0]}" : "https://${aws_cloudfront_distribution.this.domain_name}"

  dns_records_a    = var.create_dns_records ? var.dns_records : {}
  dns_records_aaaa = var.create_dns_records && var.create_aaaa_records ? var.dns_records : {}

  distribution_tags = merge(var.tags, var.distribution_tags)
}
