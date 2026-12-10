variables {
  name = "example-frontend"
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

run "unset_keeps_the_spa_fallback_for_both_codes_and_the_single_read_statement" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 2 && alltrue([for r in aws_cloudfront_distribution.this.custom_error_response : r.response_page_path == "/index.html" && r.response_code == 200])
    error_message = "With not_found_page_path unset, 403 and 404 must both still fall back to the shell with a 200, so client-side routes resolve and existing consumers plan no change."
  }

  assert {
    condition     = toset([for r in aws_cloudfront_distribution.this.custom_error_response : r.error_code]) == toset([403, 404])
    error_message = "With not_found_page_path unset, the fallback must cover exactly the default 403 and 404."
  }

  assert {
    condition     = length(local.bucket_policy_statements) == 1 && local.bucket_policy_statements[0].Action == "s3:GetObject"
    error_message = "With not_found_page_path unset, the bucket policy must keep its single GetObject statement, so existing bucket policies plan no change."
  }
}

run "set_serves_the_page_with_a_real_404_and_keeps_403_on_the_shell" {
  command = plan

  variables {
    not_found_page_path = "/404.html"
  }

  assert {
    condition = length([
      for r in aws_cloudfront_distribution.this.custom_error_response : r
      if r.error_code == 404 && r.response_code == 404 && r.response_page_path == "/404.html"
    ]) == 1
    error_message = "With not_found_page_path set, 404 must serve that page with a 404 status, so search engines see a real not-found rather than a soft 404."
  }

  assert {
    condition = length([
      for r in aws_cloudfront_distribution.this.custom_error_response : r
      if r.error_code == 403 && r.response_code == 200 && r.response_page_path == "/index.html"
    ]) == 1 && length(aws_cloudfront_distribution.this.custom_error_response) == 2
    error_message = "With not_found_page_path set, 403 must still fall back to the shell and 404 must no longer, otherwise CloudFront sees a duplicate error code."
  }

  assert {
    condition     = length(local.bucket_policy_statements) == 2 && local.bucket_policy_statements[1].Action == "s3:ListBucket" && local.bucket_policy_statements[1].Sid == "AllowCloudFrontListForMissingKeys"
    error_message = "With not_found_page_path set, CloudFront needs s3:ListBucket on the bucket, so a missing key reaches it as a 404 rather than an S3 403."
  }
}

run "set_with_a_gate_merges_into_one_list_statement_and_keeps_the_gate_403" {
  command = plan

  variables {
    not_found_page_path = "/404.html"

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
    condition     = length(local.bucket_policy_statements) == 2 && length([for s in local.bucket_policy_statements : s if s.Action == "s3:ListBucket"]) == 1
    error_message = "With both a gate and not_found_page_path, the policy must carry one ListBucket statement, not two with the same Sid."
  }

  assert {
    condition = length([
      for r in aws_cloudfront_distribution.this.custom_error_response : r
      if r.error_code == 403 && r.response_code == 403 && r.response_page_path == "/_auth/session-required"
    ]) == 1
    error_message = "not_found_page_path must leave the gate's 403 sign-in-required page alone."
  }

  assert {
    condition = length([
      for r in aws_cloudfront_distribution.this.custom_error_response : r
      if r.error_code == 404 && r.response_code == 404 && r.response_page_path == "/404.html"
    ]) == 1 && length(aws_cloudfront_distribution.this.custom_error_response) == 2
    error_message = "With both a gate and not_found_page_path, the only responses must be the gate's 403 and the 404 page: nothing falls back to the shell."
  }
}

run "a_path_without_a_leading_slash_is_rejected" {
  command = plan

  variables {
    not_found_page_path = "404.html"
  }

  expect_failures = [var.not_found_page_path]
}

run "a_wildcard_path_is_rejected" {
  command = plan

  variables {
    not_found_page_path = "/errors/*"
  }

  expect_failures = [var.not_found_page_path]
}
