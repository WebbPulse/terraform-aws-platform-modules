variables {
  name    = "example-production-frontend"
  aliases = ["example.com", "www.example.com"]

  acm_certificate_arn = "arn:aws:acm:us-east-1:111122223333:certificate/00000000-0000-0000-0000-000000000000"

  viewer_request_function = {
    domain            = "example.com"
    prerendered_paths = ["/pricing", "/legal/terms"]
  }

  api_origin = {
    domain_name = "api.example.com"
  }
}

provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

run "without_the_input_nothing_changes" {
  command = plan

  variables {
    api_origin = null
    viewer_request_function = {
      domain = "example.com"
    }
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.origin) == 1
    error_message = "Without api_origin the distribution must keep its single S3 origin."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior) == 0
    error_message = "Without api_origin no ordered behavior may be rendered, so an existing consumer plans no change."
  }

  assert {
    condition     = toset([for r in aws_cloudfront_distribution.this.custom_error_response : r.error_code]) == toset([403, 404])
    error_message = "Without api_origin both 403 and 404 must still fall back to the shell."
  }

  assert {
    condition     = length(local.bucket_policy_statements) == 1
    error_message = "Without api_origin the bucket policy must keep its single GetObject statement."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.viewer_request[0].code, "request.uri = uri + '/index.html';") && !strcontains(aws_cloudfront_function.viewer_request[0].code, "prerendered")
    error_message = "Without prerendered_paths the function must keep rewriting extensionless paths to <path>/index.html, byte for byte as before."
  }
}

run "the_api_is_an_uncached_https_origin_behind_the_first_ordered_behavior" {
  command = plan

  assert {
    condition = length([
      for o in aws_cloudfront_distribution.this.origin : o
      if o.origin_id == "api" && o.domain_name == "api.example.com" && one(o.custom_origin_config).origin_protocol_policy == "https-only" && one(o.custom_origin_config).origin_read_timeout == 30 && one(o.custom_origin_config).origin_ssl_protocols == toset(["TLSv1.2"])
    ]) == 1
    error_message = "api_origin must add one HTTPS-only TLSv1.2 custom origin for the API host, with the 30 second read timeout that covers API Gateway's 29 second limit."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].path_pattern == "/api/*" && aws_cloudfront_distribution.this.ordered_cache_behavior[0].target_origin_id == "api"
    error_message = "The API behavior must be the first ordered behavior, routing /api/* to the API origin."
  }

  assert {
    condition     = toset(aws_cloudfront_distribution.this.ordered_cache_behavior[0].allowed_methods) == toset(["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]) && aws_cloudfront_distribution.this.ordered_cache_behavior[0].viewer_protocol_policy == "https-only"
    error_message = "The API behavior must allow every method over HTTPS only; a redirect would drop a POST body."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].cache_policy_id == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" && aws_cloudfront_distribution.this.ordered_cache_behavior[0].origin_request_policy_id == "b689b0a8-53d0-40ab-baf2-68738e2966ac"
    error_message = "The API behavior must use the managed CachingDisabled and AllViewerExceptHostHeader policies, so nothing is cached and the API sees every header but Host, every cookie and the query string."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association) == 0 && try(length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].trusted_key_groups), 0) == 0
    error_message = "The API behavior must run no viewer-request function, which would rewrite API paths as SPA routes, and require no signed cookie."
  }
}

run "api_errors_reach_the_viewer_and_the_function_resolves_spa_routes" {
  command = plan

  variables {
    spa_fallback_error_codes = [403, 404]
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "With api_origin no custom error response may be rendered: they are distribution-wide and would turn the API's own 403 and 404 into the SPA shell."
  }

  assert {
    condition     = length(local.bucket_policy_statements) == 2 && local.bucket_policy_statements[1].Action == "s3:ListBucket"
    error_message = "With api_origin CloudFront needs s3:ListBucket so a missing asset is a plain 404 rather than an S3 403."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.viewer_request[0].code, "var prerendered = {\"/legal/terms\":true,\"/pricing\":true};")
    error_message = "The function must carry the prerendered routes as a lookup table."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.viewer_request[0].code, "request.uri = prerendered[route] === true ? route + '/index.html' : '/index.html';")
    error_message = "The function must send a prerendered route to its own document and every other SPA route to the shell."
  }
}

run "custom_headers_are_sent_to_the_api_origin" {
  command = plan

  variables {
    api_origin_custom_headers = {
      X-Origin-Verify = "not-a-real-secret"
    }
  }

  assert {
    condition = length([
      for o in aws_cloudfront_distribution.this.origin : o
      if o.origin_id == "api" && length([for h in o.custom_header : h if h.name == "X-Origin-Verify" && h.value == "not-a-real-secret"]) == 1
    ]) == 1
    error_message = "api_origin_custom_headers must be added to the API origin."
  }
}

run "behind_a_gate_the_api_403_passes_through_and_only_the_bundle_stays_signed" {
  command = plan

  variables {
    viewer_request_function = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/assets/*", "*.png"]
      unsigned_document_routes                               = true
    }
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].path_pattern == "/api/*" && length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].function_association) == 0 && try(length(aws_cloudfront_distribution.this.ordered_cache_behavior[0].trusted_key_groups), 0) == 0
    error_message = "Behind a gate the API behavior must carry no function and no trusted key group: the API's gate authorizer checks the forwarded cookie as it does on a direct call."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.ordered_cache_behavior[0].origin_request_policy_id == "b689b0a8-53d0-40ab-baf2-68738e2966ac" && contains(aws_cloudfront_distribution.this.ordered_cache_behavior[0].allowed_methods, "POST")
    error_message = "The API behavior must forward every viewer header and cookie (AllViewerExceptHostHeader), so the gate authorizer still receives and signature-checks the CloudFront session cookie."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association).function_arn == "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
    error_message = "Behind a gate with api_origin the default behavior must keep the gate function, which redirects a viewer without a session and refuses non-HTML paths; tests/gated_api_origin_unsigned_default.tftest.hcl covers its missing trusted_key_groups."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "With api_origin there must be no custom error response at all, not even the gate's 403 sign-in page, so the API's own 403 reaches the viewer."
  }

  assert {
    condition = [
      for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern
      if contains(["/assets/*", "*.png"], b.path_pattern) && length(b.function_association) == 0 && one(b.trusted_key_groups) == "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
    ] == ["/assets/*", "*.png"]
    error_message = "Each signed_path_patterns entry must be an ordered behavior that CloudFront signature-checks, with no function, in the order given."
  }

  assert {
    condition     = [for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern] == ["/api/*", "/_auth/*", "/index.html", "/assets/*", "*.png"]
    error_message = "The signed patterns must come after the API, auth and shell behaviors, so a pattern such as *.png cannot capture a path those serve."
  }

  assert {
    condition     = contains([for i in one(one(aws_cloudfront_response_headers_policy.security).custom_headers_config).items : "${i.header}=${i.value}"], "X-Robots-Tag=noindex, nofollow")
    error_message = "The unsigned pages of a gated staging distribution must send X-Robots-Tag noindex, nofollow."
  }
}

run "without_api_origin_a_gate_keeps_its_signed_default_and_sign_in_page" {
  command = plan

  variables {
    viewer_request_function = null
    api_origin              = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
    }
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior[0].trusted_key_groups) == "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d" && contains([for r in aws_cloudfront_distribution.this.custom_error_response : r.error_code], 403)
    error_message = "A gate without api_origin must keep trusted_key_groups on the default behavior and the 403 sign-in page."
  }

  assert {
    condition     = !contains([for i in one(one(aws_cloudfront_response_headers_policy.security).custom_headers_config).items : i.header], "X-Robots-Tag")
    error_message = "X-Robots-Tag is added only for the unsigned api_origin shape, so existing gated consumers plan no change."
  }
}

run "a_gate_with_api_origin_and_no_signed_patterns_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      unsigned_document_routes                               = true
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "a_gate_with_api_origin_without_unsigned_document_routes_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/assets/*", "*.png"]
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "unsigned_document_routes_without_api_origin_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
    api_origin              = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/assets/*", "*.png"]
      unsigned_document_routes                               = true
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "signing_the_shell_with_api_origin_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/assets/*", "*.png"]
      unsigned_document_routes                               = true
      sign_spa_shell                                         = true
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "a_gate_with_api_origin_and_a_caller_owned_headers_policy_is_refused" {
  command = plan

  variables {
    viewer_request_function    = null
    response_headers_policy_id = "67f7725c-6f97-4210-82d7-5512b31e9d03"
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/assets/*", "*.png"]
      unsigned_document_routes                               = true
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "a_whole_site_signed_pattern_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
    access_gate = {
      key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
      viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
      login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
      login_origin_access_control_id                         = "E1EXAMPLEOAC1"
      auth_path_pattern                                      = "/_auth/*"
      cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
      signed_path_patterns                                   = ["/*"]
      unsigned_document_routes                               = true
    }
  }

  expect_failures = [var.access_gate]
}

run "a_not_found_page_is_refused" {
  command = plan

  variables {
    not_found_page_path = "/404.html"
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "a_built_function_without_prerendered_paths_is_refused" {
  command = plan

  variables {
    viewer_request_function = {
      domain = "example.com"
    }
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "no_viewer_request_function_is_refused" {
  command = plan

  variables {
    viewer_request_function = null
  }

  expect_failures = [aws_cloudfront_distribution.this]
}

run "a_path_pattern_without_a_wildcard_is_refused" {
  command = plan

  variables {
    api_origin = {
      domain_name  = "api.example.com"
      path_pattern = "/api"
    }
  }

  expect_failures = [var.api_origin]
}

run "a_read_timeout_over_sixty_seconds_is_refused" {
  command = plan

  variables {
    api_origin = {
      domain_name  = "api.example.com"
      read_timeout = 90
    }
  }

  expect_failures = [var.api_origin]
}

run "a_url_instead_of_a_host_is_refused" {
  command = plan

  variables {
    api_origin = {
      domain_name = "https://api.example.com/api"
    }
  }

  expect_failures = [var.api_origin]
}

run "a_prerendered_path_with_a_trailing_slash_is_refused" {
  command = plan

  variables {
    viewer_request_function = {
      domain            = "example.com"
      prerendered_paths = ["/pricing/"]
    }
  }

  expect_failures = [var.viewer_request_function]
}
