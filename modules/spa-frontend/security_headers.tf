resource "aws_cloudfront_response_headers_policy" "security" {
  count = local.security_headers_create ? 1 : 0

  name    = local.security_headers_name
  comment = "Security headers for ${var.name}"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = var.security_headers.hsts_max_age_seconds
      include_subdomains         = var.security_headers.hsts_include_subdomains
      preload                    = var.security_headers.hsts_preload
      override                   = true
    }

    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "DENY"
      override     = true
    }

    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }

    dynamic "content_security_policy" {
      for_each = local.csp_mode == "enforce" ? [local.content_security_policy] : []

      content {
        content_security_policy = content_security_policy.value
        override                = true
      }
    }
  }

  dynamic "custom_headers_config" {
    for_each = length(local.security_custom_headers) > 0 ? [local.security_custom_headers] : []

    content {
      dynamic "items" {
        for_each = custom_headers_config.value

        content {
          header   = items.value.header
          value    = items.value.value
          override = true
        }
      }
    }
  }

  dynamic "remove_headers_config" {
    for_each = var.security_headers.remove_server_header ? ["Server"] : []

    content {
      items {
        header = remove_headers_config.value
      }
    }
  }

  lifecycle {
    precondition {
      condition     = local.csp_mode == "off" || length(local.content_security_policy) <= 1783
      error_message = "The rendered Content-Security-Policy is longer than the 1783 characters CloudFront accepts in a response headers policy; trim security_headers.content_security_policy sources, for example with a wildcard host."
    }

    precondition {
      condition     = !var.security_headers.permissions_policy.enabled || length(local.permissions_policy) <= 1783
      error_message = "The rendered Permissions-Policy is longer than the 1783 characters CloudFront accepts in a header value; shorten security_headers.permissions_policy.features."
    }
  }
}
