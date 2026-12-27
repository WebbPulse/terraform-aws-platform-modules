mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
}

variables {
  name                 = "webbpulse-mail"
  mail_bucket_name     = "webbpulse-mail-inbound"
  from_address         = "forwarder@webbpulse.com"
  from_label           = "webbpulse"
  default_destinations = ["personal@gmail.com"]
}

run "a_label_that_would_break_the_quoted_from_is_rejected" {
  command = plan

  variables {
    from_label = "web\"bpulse"
  }

  expect_failures = [var.from_label]
}

run "an_empty_label_is_rejected" {
  command = plan

  variables {
    from_label = "  "
  }

  expect_failures = [var.from_label]
}

run "a_from_address_must_be_one_address" {
  command = plan

  variables {
    from_address = "Forwarder <forwarder@webbpulse.com>"
  }

  expect_failures = [var.from_address]
}

run "a_route_key_must_be_an_address_or_a_domain" {
  command = plan

  variables {
    routes = { "webbpulse.com" = ["personal@gmail.com"] }
  }

  expect_failures = [var.routes]
}

run "a_route_destination_must_be_an_address" {
  command = plan

  variables {
    routes = { "@webbpulse.com" = ["not an address"] }
  }

  expect_failures = [var.routes]
}

run "a_default_destination_must_be_an_address" {
  command = plan

  variables {
    default_destinations = ["gmail"]
  }

  expect_failures = [var.default_destinations]
}

run "an_empty_default_is_allowed" {
  command = plan

  variables {
    default_destinations = []
  }
}

run "the_size_limit_cannot_exceed_what_ses_v2_accepts" {
  command = plan

  variables {
    max_message_bytes = 41943041
  }

  expect_failures = [var.max_message_bytes]
}

run "the_prefix_must_not_widen_the_grant" {
  command = plan

  variables {
    mail_object_prefix = "inbound/*"
  }

  expect_failures = [var.mail_object_prefix]
}

run "a_receipt_rule_arn_must_name_a_rule" {
  command = plan

  variables {
    receipt_rule_arn = "arn:aws:ses:us-west-2:123456789012:receipt-rule-set/inbound"
  }

  expect_failures = [var.receipt_rule_arn]
}

run "a_trusted_sender_domain_must_be_a_bare_lowercase_domain" {
  command = plan

  variables {
    trusted_sender_domains = ["@Microsoft.com"]
  }

  expect_failures = [var.trusted_sender_domains]
}

run "a_store_only_address_must_be_a_bare_lowercase_address" {
  command = plan

  variables {
    store_only_addresses = ["Flagvane-Staging+e2e@webbpulse.com"]
  }

  expect_failures = [var.store_only_addresses]
}

run "store_only_addresses_reach_the_handler" {
  command = plan

  variables {
    store_only_addresses = ["flagvane-staging@webbpulse.com", "watchlamp-staging@webbpulse.com"]
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables["STORE_ONLY_ADDRESSES"] == "flagvane-staging@webbpulse.com,watchlamp-staging@webbpulse.com"
    error_message = "The store-only addresses reach the handler as one comma separated variable."
  }
}

run "trusted_sender_domains_reach_the_handler" {
  command = plan

  variables {
    trusted_sender_domains = ["microsoft.com", "accounts.google.com"]
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables["TRUSTED_SENDER_DOMAINS"] == "microsoft.com,accounts.google.com"
    error_message = "The trusted sender domains reach the handler as one comma separated variable."
  }
}
