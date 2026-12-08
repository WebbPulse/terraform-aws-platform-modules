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

run "all_mode_writes_every_record_into_the_zone" {
  command = plan

  assert {
    condition     = length(aws_route53_record.dkim) == 3 && alltrue([for record in aws_route53_record.dkim : record.zone_id == "Z0EXAMPLE000001" && record.type == "CNAME"])
    error_message = "record_mode all must write the three Easy DKIM CNAMEs into zone_id."
  }

  assert {
    condition     = aws_route53_record.dkim[0].name == "tokena._domainkey.example.com" && aws_route53_record.dkim[0].records == toset(["tokena.dkim.amazonses.com"])
    error_message = "A DKIM CNAME must sit at <token>._domainkey.<domain> and point at <token>.dkim.amazonses.com."
  }

  assert {
    condition     = toset(keys(aws_route53_record.zone_owner)) == toset(["mail_from_mx", "mail_from_spf", "apex_txt", "dmarc"])
    error_message = "record_mode all must write the MAIL FROM MX and TXT, the apex TXT and DMARC, and no apex MX while apex_mx_enabled is false."
  }

  assert {
    condition     = length(output.external_records) == 0
    error_message = "Nothing is left for a zone owner when the module writes every record."
  }
}

run "the_mail_from_records_align_spf_with_the_ses_region" {
  command = plan

  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.this.mail_from_domain == "mail.example.com"
    error_message = "The MAIL FROM domain defaults to mail.<domain>."
  }

  assert {
    condition     = aws_route53_record.zone_owner["mail_from_mx"].name == "mail.example.com" && aws_route53_record.zone_owner["mail_from_mx"].records == toset(["10 feedback-smtp.us-west-2.amazonses.com"])
    error_message = "The MAIL FROM MX must point at feedback-smtp in the SES provider's region, not the records provider's."
  }

  assert {
    condition     = aws_route53_record.zone_owner["mail_from_spf"].records == toset(["v=spf1 include:amazonses.com ~all"])
    error_message = "The MAIL FROM SPF must include amazonses.com."
  }
}

run "the_apex_spf_merges_extra_includes_and_keeps_other_txt_values" {
  command = plan

  variables {
    spf_includes    = ["_spf.google.com"]
    apex_txt_values = ["google-site-verification=abc"]
  }

  assert {
    condition     = output.apex_spf_value == "v=spf1 include:amazonses.com include:_spf.google.com ~all"
    error_message = "The apex SPF must carry amazonses.com first, then each spf_includes entry, then ~all."
  }

  assert {
    condition     = aws_route53_record.zone_owner["apex_txt"].records == toset(["v=spf1 include:amazonses.com include:_spf.google.com ~all", "google-site-verification=abc"])
    error_message = "The apex TXT record set must hold the SPF string and every apex_txt_values entry, because Route 53 keeps them in one set."
  }
}

run "dmarc_defaults_to_p_none_with_an_rua_address" {
  command = plan

  assert {
    condition     = output.dmarc_value == "v=DMARC1; p=none; rua=mailto:dmarc@example.com"
    error_message = "DMARC must default to p=none with aggregate reports to dmarc@<domain>."
  }

  assert {
    condition     = aws_route53_record.zone_owner["dmarc"].name == "_dmarc.example.com"
    error_message = "DMARC is published at _dmarc.<domain>."
  }
}

run "the_dmarc_policy_and_report_addresses_are_inputs" {
  command = plan

  variables {
    dmarc_policy        = "quarantine"
    dmarc_rua_addresses = ["a@example.com", "b@example.net"]
  }

  assert {
    condition     = output.dmarc_value == "v=DMARC1; p=quarantine; rua=mailto:a@example.com,mailto:b@example.net"
    error_message = "dmarc_policy and dmarc_rua_addresses must reach the DMARC value."
  }
}

run "the_apex_mx_waits_for_the_cutover_flag" {
  command = plan

  variables {
    apex_mx_enabled = true
  }

  assert {
    condition     = aws_route53_record.zone_owner["apex_mx"].name == "example.com" && aws_route53_record.zone_owner["apex_mx"].records == toset(["10 inbound-smtp.us-west-2.amazonaws.com"])
    error_message = "apex_mx_enabled must write the apex MX to inbound-smtp in the SES region."
  }
}

run "dkim_only_mode_writes_only_the_dkim_cnames" {
  command = plan

  variables {
    record_mode = "dkim_only"
  }

  assert {
    condition     = length(aws_route53_record.dkim) == 3 && length(aws_route53_record.zone_owner) == 0
    error_message = "record_mode dkim_only must write the three DKIM CNAMEs and nothing else, since the writer role refuses every other type."
  }

  assert {
    condition     = alltrue([for record in aws_route53_record.dkim : endswith(record.name, "._domainkey.example.com")])
    error_message = "Every record written in dkim_only mode must sit under _domainkey.<domain>, the only names the writer role may touch."
  }

  assert {
    condition     = toset(keys(output.external_records)) == toset(["mail_from_mx", "mail_from_spf", "apex_txt", "dmarc"])
    error_message = "dkim_only mode must hand the zone owner every non-DKIM record, and no apex MX while apex_mx_enabled is false."
  }

  assert {
    condition     = output.external_records["mail_from_mx"].records == ["10 feedback-smtp.us-west-2.amazonses.com"] && output.external_records["dmarc"].records == ["v=DMARC1; p=none; rua=mailto:dmarc@example.com"]
    error_message = "external_records must carry the exact values the module would have written."
  }

  assert {
    condition     = output.apex_mx_record.records == ["10 inbound-smtp.us-west-2.amazonaws.com"] && output.apex_mx_target == "inbound-smtp.us-west-2.amazonaws.com"
    error_message = "The apex MX value must be available for staging even while apex_mx_enabled is false."
  }
}

run "dkim_only_mode_hands_over_the_apex_mx_once_enabled" {
  command = plan

  variables {
    record_mode     = "dkim_only"
    apex_mx_enabled = true
  }

  assert {
    condition     = contains(keys(output.external_records), "apex_mx") && length(aws_route53_record.zone_owner) == 0
    error_message = "In dkim_only mode apex_mx_enabled adds the apex MX to external_records and still writes nothing but DKIM."
  }
}

run "none_mode_writes_nothing_and_hands_over_everything" {
  command = plan

  variables {
    record_mode = "none"
    zone_id     = null
  }

  assert {
    condition     = length(aws_route53_record.dkim) == 0 && length(aws_route53_record.zone_owner) == 0
    error_message = "record_mode none must write no records."
  }

  assert {
    condition     = toset(keys(output.external_records)) == toset(["dkim_0", "dkim_1", "dkim_2", "mail_from_mx", "mail_from_spf", "apex_txt", "dmarc"])
    error_message = "record_mode none must hand every record to the zone owner, the DKIM CNAMEs included."
  }
}
