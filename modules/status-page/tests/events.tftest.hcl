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

run "each_component_gets_a_rule_matching_exactly_its_alarm_state_changes" {
  command = plan

  assert {
    condition     = toset(keys(aws_cloudwatch_event_rule.alarm_state)) == toset(["api", "runs"])
    error_message = "Every component must get its own rule: one rule per component keeps each event pattern small and lets a component be added without touching the others."
  }

  assert {
    condition = jsondecode(aws_cloudwatch_event_rule.alarm_state["api"].event_pattern) == {
      source        = ["aws.cloudwatch"]
      "detail-type" = ["CloudWatch Alarm State Change"]
      resources = [
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-5xx",
        "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-staging-api-latency",
      ]
    }
    error_message = "The api rule must match CloudWatch alarm state changes of exactly the api alarms; a broader pattern invokes the generator on every alarm in the account."
  }

  assert {
    condition     = aws_cloudwatch_event_rule.alarm_state["runs"].name == "example-staging-status-runs"
    error_message = "Rules must be named <name>-<component key> so each one is traceable to its component."
  }

  assert {
    condition     = alltrue([for permission in values(aws_lambda_permission.alarm_state) : permission.principal == "events.amazonaws.com" && permission.action == "lambda:InvokeFunction"])
    error_message = "Each rule needs its own EventBridge invoke permission on the generator, or the rule fires into a denied target and the page never flips."
  }
}

run "the_refresh_schedule_defaults_to_hourly_and_sends_the_contract_input" {
  command = plan

  assert {
    condition     = aws_cloudwatch_event_rule.refresh[0].schedule_expression == "rate(1 hour)"
    error_message = "The refresh schedule must default to rate(1 hour), which heals missed events and stays inside the free tier."
  }

  assert {
    condition     = jsondecode(aws_cloudwatch_event_target.refresh[0].input) == { status_page = "refresh" }
    error_message = "The scheduled refresh must send {\"status_page\": \"refresh\"}, the payload the webbpulse-python handler recognizes."
  }
}

run "a_null_schedule_creates_no_refresh_rule" {
  command = plan

  variables {
    refresh_schedule_expression = null
  }

  assert {
    condition     = length(aws_cloudwatch_event_rule.refresh) == 0 && length(aws_lambda_permission.refresh) == 0
    error_message = "refresh_schedule_expression = null must create no schedule and no permission."
  }
}
