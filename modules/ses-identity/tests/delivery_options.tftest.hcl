variables {
  configuration_set_name = "example-transactional"
  domain                 = "example.com"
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

run "a_null_tls_policy_still_writes_the_delivery_options_block" {
  command = plan

  assert {
    condition     = length(aws_sesv2_configuration_set.this.delivery_options) == 1
    error_message = "The delivery_options block must be written even with tls_policy null, or the plan drifts on max_delivery_seconds."
  }

  assert {
    condition     = aws_sesv2_configuration_set.this.delivery_options[0].tls_policy == null
    error_message = "A null tls_policy must leave the policy unset."
  }

  assert {
    condition     = aws_sesv2_configuration_set.this.delivery_options[0].max_delivery_seconds == null
    error_message = "The module must not set max_delivery_seconds."
  }
}

run "a_tls_policy_is_written_into_the_delivery_options_block" {
  command = plan

  variables {
    tls_policy = "REQUIRE"
  }

  assert {
    condition     = length(aws_sesv2_configuration_set.this.delivery_options) == 1
    error_message = "Expected exactly one delivery_options block."
  }

  assert {
    condition     = aws_sesv2_configuration_set.this.delivery_options[0].tls_policy == "REQUIRE"
    error_message = "tls_policy must be written into the delivery_options block."
  }
}
