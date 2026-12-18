resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  is_ipv6_enabled     = var.ipv6_enabled
  comment             = var.comment
  default_root_object = var.default_root_object
  aliases             = var.aliases
  price_class         = var.price_class

  origin {
    domain_name              = aws_s3_bucket.this.bucket_regional_domain_name
    origin_id                = var.origin_id
    origin_access_control_id = aws_cloudfront_origin_access_control.this.id
  }

  dynamic "origin" {
    for_each = local.gate_enabled ? [1] : []

    content {
      domain_name              = var.access_gate.login_origin_domain_name
      origin_id                = var.access_gate.login_origin_id
      origin_access_control_id = var.access_gate.login_origin_access_control_id

      custom_origin_config {
        http_port              = 80
        https_port             = 443
        origin_protocol_policy = "https-only"
        origin_ssl_protocols   = ["TLSv1.2"]
      }
    }
  }

  dynamic "origin" {
    for_each = local.api_origin_enabled ? [var.api_origin] : []

    content {
      domain_name = origin.value.domain_name
      origin_id   = origin.value.origin_id

      custom_origin_config {
        http_port              = 80
        https_port             = 443
        origin_protocol_policy = "https-only"
        origin_ssl_protocols   = ["TLSv1.2"]
        origin_read_timeout    = origin.value.read_timeout
      }

      dynamic "custom_header" {
        for_each = nonsensitive(toset(keys(var.api_origin_custom_headers)))

        content {
          name  = custom_header.value
          value = var.api_origin_custom_headers[custom_header.value]
        }
      }
    }
  }

  dynamic "origin" {
    for_each = local.gate_api_proxy_enabled ? [1] : []

    content {
      domain_name = var.access_gate.api_origin_domain_name
      origin_id   = var.access_gate.api_origin_id

      custom_origin_config {
        http_port              = 80
        https_port             = 443
        origin_protocol_policy = "https-only"
        origin_ssl_protocols   = ["TLSv1.2"]
      }
    }
  }

  default_cache_behavior {
    target_origin_id       = var.origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id            = local.use_policies ? var.cache_policy_id : null
    origin_request_policy_id   = local.use_policies ? var.origin_request_policy_id : null
    response_headers_policy_id = local.response_headers_policy_id

    dynamic "forwarded_values" {
      for_each = local.use_policies ? [] : [var.forwarded_values]

      content {
        query_string = forwarded_values.value.query_string
        headers      = forwarded_values.value.headers

        cookies {
          forward = forwarded_values.value.cookies_forward
        }
      }
    }

    min_ttl     = local.use_policies ? null : var.forwarded_values.min_ttl
    default_ttl = local.use_policies ? null : var.forwarded_values.default_ttl
    max_ttl     = local.use_policies ? null : var.forwarded_values.max_ttl

    trusted_key_groups = local.gate_unsigned_documents ? [] : local.gate_enabled ? [var.access_gate.key_group_id] : null

    dynamic "function_association" {
      for_each = local.viewer_request_function_arn == null ? [] : [local.viewer_request_function_arn]

      content {
        event_type   = "viewer-request"
        function_arn = function_association.value
      }
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.api_origin_enabled ? [var.api_origin] : []

    content {
      path_pattern             = ordered_cache_behavior.value.path_pattern
      target_origin_id         = ordered_cache_behavior.value.origin_id
      viewer_protocol_policy   = "https-only"
      allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods           = ["GET", "HEAD"]
      compress                 = true
      cache_policy_id          = local.managed_cache_policy_caching_disabled
      origin_request_policy_id = local.managed_origin_request_policy_all_viewer_except_host_header
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.gate_enabled ? var.public_paths : []

    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = var.origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true

      cache_policy_id            = local.use_policies ? var.cache_policy_id : null
      origin_request_policy_id   = local.use_policies ? var.origin_request_policy_id : null
      response_headers_policy_id = local.response_headers_policy_id

      dynamic "forwarded_values" {
        for_each = local.use_policies ? [] : [var.forwarded_values]

        content {
          query_string = forwarded_values.value.query_string
          headers      = forwarded_values.value.headers

          cookies {
            forward = forwarded_values.value.cookies_forward
          }
        }
      }

      min_ttl     = local.use_policies ? null : var.forwarded_values.min_ttl
      default_ttl = local.use_policies ? null : var.forwarded_values.default_ttl
      max_ttl     = local.use_policies ? null : var.forwarded_values.max_ttl
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.gate_enabled ? [1] : []

    content {
      path_pattern             = var.access_gate.auth_path_pattern
      target_origin_id         = var.access_gate.login_origin_id
      viewer_protocol_policy   = "https-only"
      allowed_methods          = ["GET", "HEAD", "OPTIONS"]
      cached_methods           = ["GET", "HEAD"]
      cache_policy_id          = var.access_gate.cache_policy_id_caching_disabled
      origin_request_policy_id = var.access_gate.origin_request_policy_id_all_viewer_except_host_header

      function_association {
        event_type   = "viewer-request"
        function_arn = var.access_gate.viewer_request_function_arn
      }
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.gate_api_proxy_enabled ? [1] : []

    content {
      path_pattern             = var.access_gate.api_path_pattern
      target_origin_id         = var.access_gate.api_origin_id
      viewer_protocol_policy   = "https-only"
      allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods           = ["GET", "HEAD"]
      cache_policy_id          = var.access_gate.cache_policy_id_caching_disabled
      origin_request_policy_id = var.access_gate.origin_request_policy_id_all_viewer_except_host_header
      trusted_key_groups       = [var.access_gate.key_group_id]

      function_association {
        event_type   = "viewer-request"
        function_arn = var.access_gate.viewer_request_function_arn
      }
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.gate_enabled ? [1] : []

    content {
      path_pattern           = local.spa_shell_path
      target_origin_id       = var.origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true

      cache_policy_id            = local.index_use_policies ? local.index_cache_policy_id : null
      origin_request_policy_id   = local.index_use_policies ? local.index_origin_request_policy_id : null
      response_headers_policy_id = local.index_response_headers_policy_id

      dynamic "forwarded_values" {
        for_each = local.index_use_policies ? [] : [var.forwarded_values]

        content {
          query_string = forwarded_values.value.query_string
          headers      = forwarded_values.value.headers

          cookies {
            forward = forwarded_values.value.cookies_forward
          }
        }
      }

      min_ttl     = local.index_use_policies ? null : var.forwarded_values.min_ttl
      default_ttl = local.index_use_policies ? null : var.forwarded_values.default_ttl
      max_ttl     = local.index_use_policies ? null : var.forwarded_values.max_ttl

      trusted_key_groups = var.access_gate.sign_spa_shell ? [var.access_gate.key_group_id] : null

      function_association {
        event_type   = "viewer-request"
        function_arn = var.access_gate.viewer_request_function_arn
      }
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.gate_unsigned_documents ? var.access_gate.signed_path_patterns : []

    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = var.origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true

      cache_policy_id            = local.use_policies ? var.cache_policy_id : null
      origin_request_policy_id   = local.use_policies ? var.origin_request_policy_id : null
      response_headers_policy_id = local.response_headers_policy_id

      dynamic "forwarded_values" {
        for_each = local.use_policies ? [] : [var.forwarded_values]

        content {
          query_string = forwarded_values.value.query_string
          headers      = forwarded_values.value.headers

          cookies {
            forward = forwarded_values.value.cookies_forward
          }
        }
      }

      min_ttl     = local.use_policies ? null : var.forwarded_values.min_ttl
      default_ttl = local.use_policies ? null : var.forwarded_values.default_ttl
      max_ttl     = local.use_policies ? null : var.forwarded_values.max_ttl

      trusted_key_groups = [var.access_gate.key_group_id]
    }
  }

  dynamic "custom_error_response" {
    for_each = toset(local.spa_fallback_error_codes)

    content {
      error_code            = custom_error_response.value
      response_code         = 200
      response_page_path    = local.spa_shell_path
      error_caching_min_ttl = var.error_caching_min_ttl
    }
  }

  dynamic "custom_error_response" {
    for_each = local.not_found_page_enabled ? [var.not_found_page_path] : []

    content {
      error_code            = 404
      response_code         = 404
      response_page_path    = custom_error_response.value
      error_caching_min_ttl = var.error_caching_min_ttl
    }
  }

  dynamic "custom_error_response" {
    for_each = local.gate_enabled && !local.gate_unsigned_documents ? [local.gate_session_required_path] : []

    content {
      error_code            = 403
      response_code         = 403
      response_page_path    = custom_error_response.value
      error_caching_min_ttl = 0
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = local.custom_domain ? null : true
    acm_certificate_arn            = local.custom_domain ? var.acm_certificate_arn : null
    ssl_support_method             = local.custom_domain ? "sni-only" : null
    minimum_protocol_version       = local.custom_domain ? var.minimum_protocol_version : null
  }

  tags = local.distribution_tags

  lifecycle {
    precondition {
      condition     = !local.api_origin_enabled || !local.not_found_page_enabled
      error_message = "api_origin and not_found_page_path cannot be combined: CloudFront custom error responses are distribution-wide, so a 404 page would also replace the API's own 404 responses."
    }

    precondition {
      condition     = !local.api_origin_enabled || !local.gate_api_proxy_enabled
      error_message = "api_origin and the access_gate api_* proxy members both proxy an API; set api_origin alone."
    }

    precondition {
      condition     = !local.api_origin_enabled || local.viewer_request_function_arn != null
      error_message = "api_origin needs a viewer-request function to resolve SPA routes, since the distribution then has no error-code fallback to the shell. Set viewer_request_function with prerendered_paths, or a viewer_request_function_arn or access gate handler that rewrites routes to the shell itself."
    }

    precondition {
      condition     = !local.api_origin_enabled || var.viewer_request_function == null || try(var.viewer_request_function.prerendered_paths, null) != null
      error_message = "api_origin with viewer_request_function needs viewer_request_function.prerendered_paths (an empty list when nothing is prerendered), so the function sends SPA routes to /index.html instead of relying on the error-code fallback api_origin removes."
    }

    precondition {
      condition     = !local.gate_unsigned_documents || length(var.access_gate.signed_path_patterns) > 0
      error_message = "api_origin behind an access gate needs access_gate.signed_path_patterns listing every non-HTML object the site serves, such as [\"/assets/*\"]: the default behavior is unsigned there, and the gate function refuses any non-HTML path it receives."
    }

    precondition {
      condition     = !local.gate_unsigned_documents || var.access_gate.unsigned_document_routes
      error_message = "api_origin behind an access gate needs a gate built with unsigned_document_routes = true, whose function checks the session's key pair id, refuses non-HTML paths and sanitizes the login return path, because the default behavior no longer has CloudFront verify the signed cookie."
    }

    precondition {
      condition     = !local.gate_enabled || local.api_origin_enabled || (!var.access_gate.unsigned_document_routes && length(var.access_gate.signed_path_patterns) == 0)
      error_message = "access_gate.unsigned_document_routes and access_gate.signed_path_patterns only apply with api_origin set; without it the default behavior stays signed and that gate function would refuse every asset."
    }

    precondition {
      condition     = !local.gate_unsigned_documents || !var.access_gate.sign_spa_shell
      error_message = "api_origin behind an access gate cannot sign the SPA shell: a viewer without a session would get CloudFront's raw 403, since there is no sign-in error page."
    }

    precondition {
      condition     = !local.gate_unsigned_documents || local.security_headers_create
      error_message = "api_origin behind an access gate needs the module-built response headers policy (security_headers.enabled with no response_headers_policy_id), which adds X-Robots-Tag noindex to the unsigned pages."
    }
  }
}

check "deprecated_origin_verify_header_value_is_unset" {
  assert {
    condition     = var.access_gate_origin_verify_header_value == null
    error_message = "access_gate_origin_verify_header_value is deprecated and ignored since 2.83.0: CloudFront no longer sends an origin verification header, and the gate's authorizer admits proxied API requests on the session cookie CloudFront already requires. Remove it from the module call; it is deleted in a later release."
  }
}
