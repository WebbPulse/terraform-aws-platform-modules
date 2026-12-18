mock_provider "aws" {}

variables {
  name    = "example-staging-frontend"
  aliases = ["staging.example.com"]

  acm_certificate_arn = "arn:aws:acm:us-east-1:111122223333:certificate/00000000-0000-0000-0000-000000000000"

  api_origin = {
    domain_name = "api.staging.example.com"
  }

  access_gate = {
    key_group_id                                           = "1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"
    viewer_request_function_arn                            = "arn:aws:cloudfront::123456789012:function/example-staging-access-gate"
    login_origin_domain_name                               = "abcdefghijklmnopqrstuvwxyz012345.lambda-url.us-west-2.on.aws"
    login_origin_access_control_id                         = "E1EXAMPLEOAC1"
    auth_path_pattern                                      = "/_auth/*"
    cache_policy_id_caching_disabled                       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
    origin_request_policy_id_all_viewer_except_host_header = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
    signed_path_patterns                                   = ["/assets/*"]
    unsigned_document_routes                               = true
  }
}

run "with_api_origin_the_gated_default_behavior_clears_its_key_group_explicitly" {
  command = plan

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].trusted_key_groups != null && length(aws_cloudfront_distribution.this.default_cache_behavior[0].trusted_key_groups) == 0
    error_message = "The unsigned default behavior must set trusted_key_groups to an empty list, not null: the AWS provider keeps the live key group on an in-place update when the argument is null, so an existing gated distribution would stay signed."
  }
}

run "with_api_origin_the_gated_default_behavior_is_unsigned" {
  command = apply

  assert {
    condition     = length(coalesce(aws_cloudfront_distribution.this.default_cache_behavior[0].trusted_key_groups, [])) == 0
    error_message = "Behind a gate with api_origin the default behavior must carry no trusted_key_groups, so a viewer without a session reaches the gate function's login redirect instead of CloudFront's raw 403."
  }
}

run "without_api_origin_the_gated_default_behavior_stays_signed" {
  command = apply

  variables {
    api_origin = null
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
    condition     = tolist(aws_cloudfront_distribution.this.default_cache_behavior[0].trusted_key_groups) == tolist(["1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d"])
    error_message = "A gate without api_origin must keep CloudFront's signature check on the default behavior."
  }
}
