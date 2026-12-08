variables {
  domain  = "example.com"
  zone_id = "Z0EXAMPLE000001"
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

provider "aws" {
  alias                       = "records"
  region                      = "us-east-1"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

override_resource {
  target          = aws_sesv2_email_identity.this
  override_during = plan
  values = {
    arn = "arn:aws:ses:us-west-2:123456789012:identity/example.com"
    dkim_signing_attributes = {
      tokens                  = ["tokena", "tokenb", "tokenc"]
      next_signing_key_length = "RSA_2048_BIT"
    }
  }
}

run "a_zone_is_required_unless_nothing_is_written" {
  command = plan

  variables {
    zone_id = null
  }

  expect_failures = [var.zone_id]
}

run "an_unknown_record_mode_is_rejected" {
  command = plan

  variables {
    record_mode = "mx_only"
  }

  expect_failures = [var.record_mode]
}

run "an_unknown_dmarc_policy_is_rejected" {
  command = plan

  variables {
    dmarc_policy = "monitor"
  }

  expect_failures = [var.dmarc_policy]
}

run "an_rua_with_a_mailto_prefix_is_rejected" {
  command = plan

  variables {
    dmarc_rua_addresses = ["mailto:dmarc@example.com"]
  }

  expect_failures = [var.dmarc_rua_addresses]
}

run "an_empty_rua_list_is_rejected" {
  command = plan

  variables {
    dmarc_rua_addresses = []
  }

  expect_failures = [var.dmarc_rua_addresses]
}

run "an_spf_include_with_its_prefix_is_rejected" {
  command = plan

  variables {
    spf_includes = ["include:_spf.google.com"]
  }

  expect_failures = [var.spf_includes]
}

run "amazonses_in_spf_includes_is_rejected" {
  command = plan

  variables {
    spf_includes = ["amazonses.com"]
  }

  expect_failures = [var.spf_includes]
}

run "a_second_spf_record_in_apex_txt_values_is_rejected" {
  command = plan

  variables {
    apex_txt_values = ["v=spf1 -all"]
  }

  expect_failures = [var.apex_txt_values]
}

run "an_uppercase_domain_is_rejected" {
  command = plan

  variables {
    domain = "Example.com"
  }

  expect_failures = [var.domain]
}
