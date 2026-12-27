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

run "a_module_managed_zone_gets_bounce_mail_from_and_its_records_by_default" {
  command = plan

  variables {
    create_dkim_records  = true
    dkim_records_zone_id = "Z0123456789ABCDEFGHIJ"
  }

  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain[0].mail_from_domain == "bounce.example.com"
    error_message = "A domain whose records the module writes must default its MAIL FROM to bounce.<domain>."
  }

  assert {
    condition     = output.mail_from_domain == "bounce.example.com"
    error_message = "The mail_from_domain output must report the defaulted MAIL FROM."
  }

  assert {
    condition     = aws_route53_record.mail_from_mx[0].name == "bounce.example.com" && one(aws_route53_record.mail_from_mx[0].records) == "10 feedback-smtp.us-west-2.amazonses.com"
    error_message = "The defaulted MAIL FROM must get its MX record in the module-managed zone."
  }

  assert {
    condition     = aws_route53_record.mail_from_spf[0].name == "bounce.example.com" && one(aws_route53_record.mail_from_spf[0].records) == "v=spf1 include:amazonses.com ~all"
    error_message = "The defaulted MAIL FROM must get its SPF record in the module-managed zone."
  }

  assert {
    condition     = aws_route53_record.mail_from_mx[0].zone_id == "Z0123456789ABCDEFGHIJ"
    error_message = "MAIL FROM records must go in dkim_records_zone_id."
  }
}

run "an_explicit_mail_from_with_explicit_records_keeps_its_name" {
  command = plan

  variables {
    mail_from_domain         = "mail.example.com"
    create_dkim_records      = true
    dkim_records_zone_id     = "Z0123456789ABCDEFGHIJ"
    create_mail_from_records = true
  }

  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain[0].mail_from_domain == "mail.example.com"
    error_message = "An explicit mail_from_domain must win over the bounce.<domain> default."
  }

  assert {
    condition     = aws_route53_record.mail_from_mx[0].name == "mail.example.com"
    error_message = "The MX record must sit at the explicit mail_from_domain."
  }
}

run "an_explicit_mail_from_without_a_managed_zone_writes_no_records" {
  command = plan

  variables {
    mail_from_domain = "bounce.example.com"
  }

  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain[0].mail_from_domain == "bounce.example.com"
    error_message = "An explicit mail_from_domain must still be set when the module writes no records."
  }

  assert {
    condition     = length(aws_route53_record.mail_from_mx) == 0 && length(aws_route53_record.mail_from_spf) == 0
    error_message = "No MAIL FROM records may be written without create_dkim_records or create_mail_from_records."
  }
}

run "a_domain_without_a_managed_zone_keeps_the_ses_default_mail_from" {
  command = plan

  assert {
    condition     = length(aws_sesv2_email_identity_mail_from_attributes.domain) == 0
    error_message = "A domain whose records the module does not write must keep the SES default MAIL FROM."
  }

  assert {
    condition     = output.mail_from_domain == null
    error_message = "The mail_from_domain output must be null on the SES default."
  }
}

run "mail_from_enabled_false_opts_a_managed_zone_out" {
  command = plan

  variables {
    create_dkim_records  = true
    dkim_records_zone_id = "Z0123456789ABCDEFGHIJ"
    mail_from_enabled    = false
  }

  assert {
    condition     = length(aws_sesv2_email_identity_mail_from_attributes.domain) == 0
    error_message = "mail_from_enabled = false must keep the SES default MAIL FROM."
  }

  assert {
    condition     = length(aws_route53_record.mail_from_mx) == 0 && length(aws_route53_record.mail_from_spf) == 0
    error_message = "mail_from_enabled = false must write no MAIL FROM records."
  }
}

run "create_mail_from_records_false_keeps_mail_from_but_skips_records" {
  command = plan

  variables {
    create_dkim_records      = true
    dkim_records_zone_id     = "Z0123456789ABCDEFGHIJ"
    create_mail_from_records = false
  }

  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain[0].mail_from_domain == "bounce.example.com"
    error_message = "create_mail_from_records = false must not turn the MAIL FROM off."
  }

  assert {
    condition     = length(aws_route53_record.mail_from_mx) == 0
    error_message = "create_mail_from_records = false must write no MAIL FROM records."
  }
}

run "a_sender_address_identity_gets_no_mail_from" {
  command = plan

  variables {
    domain         = null
    sender_address = "noreply@example.com"
  }

  assert {
    condition     = length(aws_sesv2_email_identity_mail_from_attributes.domain) == 0 && output.mail_from_domain == null
    error_message = "A sender address identity must get no custom MAIL FROM."
  }
}

run "a_mail_from_outside_the_domain_is_rejected" {
  command = plan

  variables {
    mail_from_domain = "bounce.other.com"
  }

  expect_failures = [aws_sesv2_configuration_set.this]
}

run "mail_from_disabled_with_a_mail_from_domain_is_rejected" {
  command = plan

  variables {
    mail_from_domain  = "bounce.example.com"
    mail_from_enabled = false
  }

  expect_failures = [aws_sesv2_configuration_set.this]
}

run "mail_from_records_with_mail_from_disabled_are_rejected" {
  command = plan

  variables {
    dkim_records_zone_id     = "Z0123456789ABCDEFGHIJ"
    mail_from_enabled        = false
    create_mail_from_records = true
  }

  expect_failures = [aws_sesv2_configuration_set.this]
}
