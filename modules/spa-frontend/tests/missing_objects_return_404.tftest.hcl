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

run "off_by_default_keeps_the_single_read_statement" {
  command = plan

  assert {
    condition     = var.missing_objects_return_404 == false
    error_message = "missing_objects_return_404 must default to false, so an existing consumer plans no change to its bucket policy."
  }

  assert {
    condition     = length(local.bucket_policy_statements) == 1 && local.bucket_policy_statements[0].Action == "s3:GetObject"
    error_message = "With missing_objects_return_404 off and neither a gate nor not_found_page_path, the bucket policy must keep only its GetObject statement."
  }

  assert {
    condition     = !contains([for s in local.bucket_policy_statements : s.Action], "s3:ListBucket")
    error_message = "The bucket policy must not grant s3:ListBucket when missing_objects_return_404 is off."
  }
}

run "on_grants_list_bucket_scoped_to_the_distribution" {
  command = plan

  variables {
    missing_objects_return_404 = true
    spa_fallback_error_codes   = []
  }

  override_resource {
    target          = aws_s3_bucket.this
    override_during = plan
    values = {
      arn = "arn:aws:s3:::example-frontend"
    }
  }

  override_resource {
    target          = aws_cloudfront_distribution.this
    override_during = plan
    values = {
      arn = "arn:aws:cloudfront::123456789012:distribution/E2EXAMPLE"
    }
  }

  assert {
    condition     = length([for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement : s if s.Action == "s3:ListBucket"]) == 1
    error_message = "With missing_objects_return_404 on, the rendered policy must carry exactly one ListBucket statement next to the read statement."
  }

  assert {
    condition = [
      for s in jsondecode(aws_s3_bucket_policy.this.policy).Statement : {
        sid       = s.Sid
        effect    = s.Effect
        principal = s.Principal.Service
        resource  = s.Resource
        source    = s.Condition.StringEquals["AWS:SourceArn"]
      } if s.Action == "s3:ListBucket"
      ] == [{
        sid       = "AllowCloudFrontListForMissingKeys"
        effect    = "Allow"
        principal = "cloudfront.amazonaws.com"
        resource  = "arn:aws:s3:::example-frontend"
        source    = "arn:aws:cloudfront::123456789012:distribution/E2EXAMPLE"
    }]
    error_message = "ListBucket must be allowed to the CloudFront service principal on the bucket ARN itself, conditioned on AWS:SourceArn equal to this distribution, the same scoping as the GetObject statement; any wider grant lets another distribution list the bucket."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "With spa_fallback_error_codes empty, no custom error response may turn the 404 back into the shell."
  }
}

run "on_with_a_not_found_page_still_carries_one_list_statement" {
  command = plan

  variables {
    missing_objects_return_404 = true
    not_found_page_path        = "/404.html"
  }

  assert {
    condition     = length([for s in local.bucket_policy_statements : s if s.Action == "s3:ListBucket"]) == 1
    error_message = "missing_objects_return_404 reuses the not_found_page_path statement, so the policy must not carry a second ListBucket statement with the same Sid."
  }
}
