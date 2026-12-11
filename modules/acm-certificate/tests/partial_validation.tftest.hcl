variables {
  domain_name               = "status.example-staging.com"
  subject_alternative_names = ["*.status.example-staging.com", "status.tenant-one.example", "status.tenant-two.example"]
  zone_id                   = "Z0EXAMPLESTAGING01"
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

provider "aws" {
  alias                       = "records"
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

run "the_defaults_write_a_record_for_every_covered_domain_and_wait_for_issuance" {
  command = plan

  assert {
    condition     = var.validation_record_domains == null && var.wait_for_validation
    error_message = "Both new inputs must default to today's behaviour, null and true, so no existing consumer's plan changes when it bumps."
  }

  assert {
    condition     = toset(keys(local.validation_records)) == toset(["status.example-staging.com", "*.status.example-staging.com", "status.tenant-one.example", "status.tenant-two.example"])
    error_message = "With validation_record_domains null the module must key one record per domain_validation_options entry, exactly as before the input existed."
  }

  assert {
    condition     = length(aws_acm_certificate_validation.this) == 1
    error_message = "wait_for_validation defaults to true, so the validation resource must still be planned for every consumer that does not opt out."
  }

  assert {
    condition     = output.unvalidated_domain_validation_options == []
    error_message = "With validation_record_domains null every covered domain gets a record, so nothing is left for the caller to publish."
  }
}

run "listing_every_covered_domain_matches_the_default" {
  command = plan

  variables {
    validation_record_domains = ["status.example-staging.com", "*.status.example-staging.com", "status.tenant-one.example", "status.tenant-two.example"]
  }

  assert {
    condition     = toset(keys(local.validation_records)) == toset(["status.example-staging.com", "*.status.example-staging.com", "status.tenant-one.example", "status.tenant-two.example"])
    error_message = "Naming every covered domain must write the same record set as the null default."
  }

  assert {
    condition     = output.unvalidated_domain_validation_options == []
    error_message = "Naming every covered domain must leave nothing unvalidated."
  }
}

run "a_subset_writes_records_only_for_the_named_domains_and_exposes_the_rest" {
  command = plan

  variables {
    validation_record_domains = ["*.status.example-staging.com"]
  }

  assert {
    condition     = keys(local.validation_records) == ["*.status.example-staging.com"]
    error_message = "Only the wildcard may get a record in zone_id: a tenant custom domain sits in a zone the caller does not own, and Route 53 rejects a record outside the zone."
  }

  assert {
    condition     = length(aws_route53_record.validation) == 1
    error_message = "Exactly one Route 53 record must be planned for a one-name subset."
  }

  assert {
    condition     = toset([for dvo in output.unvalidated_domain_validation_options : dvo.domain_name]) == toset(["status.example-staging.com", "status.tenant-one.example", "status.tenant-two.example"])
    error_message = "Every covered domain outside the subset must appear in unvalidated_domain_validation_options, so the caller can surface its CNAME to whoever owns that domain."
  }

  assert {
    condition     = length(aws_acm_certificate_validation.this) == 1
    error_message = "A subset alone must not stop the module waiting: the other names may already validate elsewhere."
  }
}

run "an_empty_subset_writes_no_record_and_needs_no_zone" {
  command = plan

  variables {
    validation_record_domains = []
    wait_for_validation       = false
    zone_id                   = null
  }

  assert {
    condition     = length(aws_route53_record.validation) == 0
    error_message = "An empty validation_record_domains must write no record at all."
  }

  assert {
    condition     = length(output.unvalidated_domain_validation_options) == 4
    error_message = "With no record written, every covered domain is left for the caller and must be in the output."
  }
}

run "skipping_the_wait_plans_no_validation_resource_and_returns_the_certificate_arn" {
  command = plan

  variables {
    wait_for_validation = false
  }

  override_resource {
    target          = aws_acm_certificate.this
    override_during = plan
    values = {
      arn = "arn:aws:acm:us-east-1:123456789012:certificate/22222222-2222-2222-2222-222222222222"
    }
  }

  assert {
    condition     = length(aws_acm_certificate_validation.this) == 0
    error_message = "wait_for_validation = false must plan no validation resource, or a pending certificate holds the apply until it times out."
  }

  assert {
    condition     = output.certificate_arn == "arn:aws:acm:us-east-1:123456789012:certificate/22222222-2222-2222-2222-222222222222"
    error_message = "Without the wait, certificate_arn must be the certificate's own arn rather than null, so the caller can still reference it."
  }

  assert {
    condition     = length(aws_acm_certificate.this) == 1
    error_message = "Skipping the wait must still issue the certificate."
  }
}

run "a_disabled_module_skipping_the_wait_still_returns_null" {
  command = plan

  variables {
    enabled             = false
    zone_id             = null
    wait_for_validation = false
  }

  assert {
    condition     = output.certificate_arn == null && output.unvalidated_domain_validation_options == []
    error_message = "A disabled module must return a null arn and no unvalidated options whatever wait_for_validation says."
  }
}

run "a_subset_with_records_still_needs_a_zone" {
  command = plan

  variables {
    validation_record_domains = ["*.status.example-staging.com"]
    zone_id                   = null
  }

  expect_failures = [var.zone_id]
}

run "a_subset_naming_an_uncovered_domain_is_rejected" {
  command = plan

  variables {
    validation_record_domains = ["other.example-staging.com"]
  }

  expect_failures = [var.validation_record_domains]
}

run "a_subset_repeating_a_name_is_rejected" {
  command = plan

  variables {
    validation_record_domains = ["*.status.example-staging.com", "*.status.example-staging.com"]
  }

  expect_failures = [var.validation_record_domains]
}
