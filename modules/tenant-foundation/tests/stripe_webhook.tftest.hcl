variables {
  product     = "flag"
  environment = "staging"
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

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_data {
  target = data.aws_partition.current
  values = {
    partition = "aws"
  }
}

override_data {
  target = data.aws_region.current
  values = {
    region = "us-west-2"
  }
}

run "the_signing_secret_is_a_standard_tier_secure_string_under_the_product_path" {
  command = plan

  assert {
    condition     = aws_ssm_parameter.stripe_webhook_secret[0].name == "/flag/staging/stripe/webhook-signing-secret"
    error_message = "The signing secret must default to /<product>/<environment>/stripe/webhook-signing-secret, so every product finds it in the same place."
  }

  assert {
    condition     = aws_ssm_parameter.stripe_webhook_secret[0].type == "SecureString"
    error_message = "The webhook signing secret must be a SecureString: anyone holding it can forge Stripe events."
  }

  assert {
    condition     = aws_ssm_parameter.stripe_webhook_secret[0].tier == "Standard"
    error_message = "The parameter must be standard tier, which is free; advanced tier is billed per parameter per month."
  }

  assert {
    condition     = aws_ssm_parameter.stripe_webhook_secret[0].key_id == "alias/aws/ssm"
    error_message = "The parameter must stay on the AWS managed aws/ssm key, which costs nothing at rest."
  }

  assert {
    condition     = output.stripe_webhook_url == null
    error_message = "With no api_base_url there is no endpoint to name, so the webhook URL output must be null."
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.stripe_webhook) == 0
    error_message = "With no service role named, the reader policy must not be attached anywhere."
  }

  assert {
    condition     = aws_iam_policy.stripe_webhook[0].name == "flag-staging-stripe-webhook"
    error_message = "The reader policy must be named after the product and environment."
  }
}

run "the_webhook_pieces_are_created_by_default" {
  command = plan

  assert {
    condition     = length(aws_ssm_parameter.stripe_webhook_secret) == 1 && length(aws_iam_policy.stripe_webhook) == 1
    error_message = "With stripe_webhook_enabled left at its default, the signing secret parameter and its reader policy must still be created, so existing callers see no change."
  }

  assert {
    condition     = output.stripe_webhook_secret_parameter_name == "/flag/staging/stripe/webhook-signing-secret"
    error_message = "With stripe_webhook_enabled left at its default, the parameter name output must still name the parameter."
  }
}

run "opting_out_creates_no_webhook_pieces_and_nulls_their_outputs" {
  command = plan

  variables {
    stripe_webhook_enabled = false
    api_base_url           = "https://api.staging.flagvane.example"
  }

  assert {
    condition     = length(aws_ssm_parameter.stripe_webhook_secret) == 0
    error_message = "Opting out must not create the signing secret parameter."
  }

  assert {
    condition     = length(aws_iam_policy.stripe_webhook) == 0 && length(aws_iam_role_policy_attachment.stripe_webhook) == 0
    error_message = "Opting out must not create the reader policy or attach it anywhere."
  }

  assert {
    condition     = output.stripe_webhook_secret_parameter_name == null && output.stripe_webhook_secret_parameter_arn == null
    error_message = "Opting out must turn the parameter outputs to null rather than fail."
  }

  assert {
    condition     = output.stripe_webhook_policy_arn == null && output.stripe_webhook_policy_json == null
    error_message = "Opting out must turn the policy outputs to null rather than fail."
  }

  assert {
    condition     = output.stripe_webhook_url == null
    error_message = "Opting out must leave no webhook URL to register, even with an api_base_url."
  }

  assert {
    condition     = output.pooled_key_alias_name == "alias/flag-staging/tenant"
    error_message = "Opting out of the webhook must leave the pooled key in place."
  }
}

run "service_roles_are_refused_when_opted_out" {
  command = plan

  variables {
    stripe_webhook_enabled = false
    service_role_names     = ["flag-staging-api"]
  }

  expect_failures = [var.service_role_names]
}

run "a_parameter_name_is_refused_when_opted_out" {
  command = plan

  variables {
    stripe_webhook_enabled               = false
    stripe_webhook_secret_parameter_name = "/flag/staging/stripe/webhook-signing-secret"
  }

  expect_failures = [var.stripe_webhook_secret_parameter_name]
}

run "the_reader_policy_grants_only_get_parameter" {
  command = plan

  assert {
    condition     = length(jsondecode(data.aws_iam_policy_document.stripe_webhook[0].json).Statement) == 1
    error_message = "The reader policy must carry exactly one statement."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.stripe_webhook[0].json).Statement[0].Resource == "arn:aws:ssm:us-west-2:123456789012:parameter/flag/staging/stripe/webhook-signing-secret"
    error_message = "The reader policy must name the one signing secret parameter, not a path wildcard."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.stripe_webhook[0].json).Statement[0].Action == "ssm:GetParameter"
    error_message = "The reader policy must grant ssm:GetParameter alone: no PutParameter, so the handler can never overwrite the secret, and no GetParametersByPath, which would reach its neighbours."
  }
}

run "service_roles_get_the_reader_policy_and_the_url_follows_the_api" {
  command = plan

  variables {
    service_role_names = ["flag-staging-api", "flag-staging-billing-worker"]
    api_base_url       = "https://api.staging.flagvane.example"
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.stripe_webhook) == 2
    error_message = "Every service role must get the reader policy."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.stripe_webhook[1].role == "flag-staging-billing-worker"
    error_message = "Attachments must follow service_role_names by position."
  }

  assert {
    condition     = output.stripe_webhook_url == "https://api.staging.flagvane.example/billing/stripe/webhook"
    error_message = "The webhook URL must be api_base_url plus the shared route /billing/stripe/webhook."
  }
}

run "a_custom_parameter_name_is_honoured" {
  command = plan

  variables {
    stripe_webhook_secret_parameter_name = "/flagvane/staging/billing/stripe-whsec"
  }

  assert {
    condition     = aws_ssm_parameter.stripe_webhook_secret[0].name == "/flagvane/staging/billing/stripe-whsec"
    error_message = "A given parameter name must replace the default path."
  }
}

run "a_hyphenated_product_is_refused" {
  command = plan

  variables {
    product = "flag-vane"
  }

  expect_failures = [var.product]
}

run "an_http_api_base_url_is_refused" {
  command = plan

  variables {
    api_base_url = "http://api.staging.flagvane.example"
  }

  expect_failures = [var.api_base_url]
}

run "a_trailing_slash_on_the_api_base_url_is_refused" {
  command = plan

  variables {
    api_base_url = "https://api.staging.flagvane.example/"
  }

  expect_failures = [var.api_base_url]
}

run "a_role_arn_in_place_of_a_role_name_is_refused" {
  command = plan

  variables {
    service_role_names = ["arn:aws:iam::123456789012:role/flag-staging-api"]
  }

  expect_failures = [var.service_role_names]
}
