variables {
  name = "example-staging-frontend"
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

run "the_default_sends_every_hardening_header" {
  command = plan

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Permissions-Policy"]) == "accelerometer=(), bluetooth=(), camera=(), display-capture=(), geolocation=(), gyroscope=(), hid=(), idle-detection=(), magnetometer=(), microphone=(), midi=(), payment=(), serial=(), usb=(), xr-spatial-tracking=()"
    error_message = "Permissions-Policy must deny every listed powerful feature to every origin by default, which is what ZAP rule 10063 asks for."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Cross-Origin-Opener-Policy"]) == "same-origin"
    error_message = "Cross-Origin-Opener-Policy must default to same-origin, so a cross-origin window that opens or is opened by the SPA gets no handle on it."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Cross-Origin-Resource-Policy"]) == "same-origin"
    error_message = "Cross-Origin-Resource-Policy must default to same-origin, so another origin cannot pull the SPA's files into its own process."
  }

  assert {
    condition     = !contains([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.header], "Cross-Origin-Embedder-Policy")
    error_message = "Cross-Origin-Embedder-Policy must be off by default: require-corp blocks every cross-origin image and font that sends no CORP header."
  }

  assert {
    condition     = alltrue([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.override])
    error_message = "Every custom security header must override what the origin sends, so S3 metadata cannot weaken it."
  }

  assert {
    condition     = [for item in aws_cloudfront_response_headers_policy.security[0].remove_headers_config[0].items : item.header] == ["Server"]
    error_message = "The origin's Server header must be removed, so responses stop advertising AmazonS3 (ZAP rule 10036)."
  }

  assert {
    condition     = strcontains(output.content_security_policy.value, "style-src 'self' 'unsafe-inline';")
    error_message = "style-src must keep 'unsafe-inline' by default, because the Site, Standupless and CarModPicker frontends inject <style> elements."
  }
}

run "each_hardening_header_can_be_tuned_per_product" {
  command = plan

  variables {
    security_headers = {
      content_security_policy = {
        style_src_unsafe_inline = false
        style_src               = ["https://fonts.googleapis.com"]
      }
      permissions_policy = {
        features = {
          camera                    = ["self"]
          fullscreen                = ["self", "https://www.youtube.com"]
          publickey-credentials-get = ["*"]
        }
      }
      cross_origin_opener_policy   = "same-origin-allow-popups"
      cross_origin_resource_policy = "same-site"
      cross_origin_embedder_policy = "credentialless"
    }
  }

  assert {
    condition     = strcontains(output.content_security_policy.value, "style-src 'self' https://fonts.googleapis.com;")
    error_message = "style_src_unsafe_inline = false must drop 'unsafe-inline' and keep the product's own style sources."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Permissions-Policy"]) == "accelerometer=(), bluetooth=(), camera=(self), display-capture=(), fullscreen=(self \"https://www.youtube.com\"), geolocation=(), gyroscope=(), hid=(), idle-detection=(), magnetometer=(), microphone=(), midi=(), payment=(), publickey-credentials-get=(*), serial=(), usb=(), xr-spatial-tracking=()"
    error_message = "A product's features must win over the deny-all default, add new features in sorted order, and quote origins while leaving self and * bare."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Cross-Origin-Opener-Policy"]) == "same-origin-allow-popups"
    error_message = "cross_origin_opener_policy must reach the header unchanged."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Cross-Origin-Resource-Policy"]) == "same-site"
    error_message = "cross_origin_resource_policy must reach the header unchanged."
  }

  assert {
    condition     = one([for item in aws_cloudfront_response_headers_policy.security[0].custom_headers_config[0].items : item.value if item.header == "Cross-Origin-Embedder-Policy"]) == "credentialless"
    error_message = "Opting into cross_origin_embedder_policy must send the header with the chosen value."
  }
}

run "every_hardening_header_can_be_turned_off" {
  command = plan

  variables {
    security_headers = {
      content_security_policy      = { mode = "enforce" }
      permissions_policy           = { enabled = false }
      cross_origin_opener_policy   = "off"
      cross_origin_resource_policy = "off"
      remove_server_header         = false
    }
  }

  assert {
    condition     = length(aws_cloudfront_response_headers_policy.security[0].custom_headers_config) == 0
    error_message = "With every custom header off and CSP enforced, no custom_headers_config block may be rendered, since CloudFront rejects an empty one."
  }

  assert {
    condition     = length(aws_cloudfront_response_headers_policy.security[0].remove_headers_config) == 0
    error_message = "remove_server_header = false must leave the origin's Server header alone."
  }
}

run "an_unknown_cross_origin_opener_policy_is_rejected" {
  command = plan

  variables {
    security_headers = { cross_origin_opener_policy = "same-site" }
  }

  expect_failures = [var.security_headers]
}

run "an_unknown_cross_origin_resource_policy_is_rejected" {
  command = plan

  variables {
    security_headers = { cross_origin_resource_policy = "none" }
  }

  expect_failures = [var.security_headers]
}

run "an_unknown_cross_origin_embedder_policy_is_rejected" {
  command = plan

  variables {
    security_headers = { cross_origin_embedder_policy = "require-cors" }
  }

  expect_failures = [var.security_headers]
}

run "a_permissions_policy_origin_with_a_path_is_rejected" {
  command = plan

  variables {
    security_headers = {
      permissions_policy = { features = { camera = ["https://example.com/path"] } }
    }
  }

  expect_failures = [var.security_headers]
}
