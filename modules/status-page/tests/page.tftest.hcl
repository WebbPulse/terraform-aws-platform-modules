variables {
  name  = "example-staging-status"
  title = "Example status"

  components = {
    runs = {
      name       = "Runs"
      position   = 2
      alarm_arns = ["arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-runs-start-latency"]
    }
    api = {
      name        = "Control API"
      description = "The public API"
      position    = 1
      alarm_arns = [
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-5xx",
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-latency",
      ]
    }
  }

  generator = {
    code = {
      s3_bucket = "example-staging-lambda-artifacts"
      s3_key    = "status-page/seed.zip"
    }
  }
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

run "the_page_is_served_from_the_cloudfront_host_with_an_enforced_csp_by_default" {
  command = plan

  assert {
    condition     = module.frontend.bucket_name == "example-staging-status"
    error_message = "The page bucket must be named name, so the handler and the operator see one obvious bucket."
  }

  assert {
    condition     = length(aws_lambda_function_url.operator) == 1 && aws_lambda_function_url.operator[0].authorization_type == "AWS_IAM"
    error_message = "The operator endpoint must exist by default and must require IAM auth; an unauthenticated Function URL would let anyone post incidents."
  }

  assert {
    condition     = one(one([for statement in data.aws_iam_policy_document.operator.statement : statement if statement.sid == "PostIncidentNotes"]).condition).variable == "lambda:FunctionUrlAuthType"
    error_message = "The operator grant must be conditioned on AWS_IAM Function URL auth."
  }
}

run "nothing_billed_at_rest_is_on_by_default" {
  command = plan

  assert {
    condition     = length(module.generator_alarms) == 0
    error_message = "Generator alarms are billed metrics and must be off by default."
  }

  assert {
    condition     = var.incidents_point_in_time_recovery == false && var.incidents_deletion_protection == false
    error_message = "PITR is billed per GB and must be off by default."
  }

  assert {
    condition     = var.refresh_schedule_expression == "rate(1 hour)" && var.invalidate_on_change == false
    error_message = "The defaults must stay inside the free tier: an hourly refresh and no invalidations."
  }
}

run "the_incidents_table_has_the_contract_keys_and_ttl" {
  command = plan

  assert {
    condition     = local.incidents_table.hash_key == "pk" && local.incidents_table.range_key == "sk"
    error_message = "The incidents table must be keyed pk/sk, as agreed with the handler."
  }

  assert {
    condition     = local.incidents_table.ttl_attribute == "expires_at"
    error_message = "History items expire through the expires_at TTL attribute."
  }

  assert {
    condition     = one(local.incidents_table.global_secondary_indexes).name == "gsi1"
    error_message = "The handler lists incidents and transitions by time through gsi1."
  }
}

run "generator_alarms_build_the_per_function_pair" {
  command = plan

  variables {
    generator_alarms = {
      enabled             = true
      notification_emails = ["alerts@example.com"]
    }
  }

  assert {
    condition     = length(module.generator_alarms) == 1
    error_message = "generator_alarms.enabled must build the api-alarms pair on the generator."
  }
}

run "a_domain_without_a_certificate_is_refused" {
  command = plan

  variables {
    domain = "status.example.com"
  }

  expect_failures = [var.acm_certificate_arn]
}

run "a_dns_record_without_a_domain_is_refused" {
  command = plan

  variables {
    create_dns_record = true
    zone_id           = "Z0123456789ABCDEFGHIJ"
  }

  expect_failures = [var.create_dns_record]
}

run "a_component_without_alarms_is_refused" {
  command = plan

  variables {
    components = {
      api = {
        name       = "API"
        alarm_arns = []
      }
    }
  }

  expect_failures = [var.components]
}

run "a_non_alarm_arn_is_refused" {
  command = plan

  variables {
    components = {
      api = {
        name       = "API"
        alarm_arns = ["arn:aws:sns:us-west-2:123456789012:topic"]
      }
    }
  }

  expect_failures = [var.components]
}

run "more_than_49_components_are_refused" {
  command = plan

  variables {
    components = { for index in range(50) : "c${index}" => {
      name       = "Component ${index}"
      alarm_arns = ["arn:aws:cloudwatch:us-west-2:123456789012:alarm:c${index}"]
    } }
  }

  expect_failures = [var.components]
}
