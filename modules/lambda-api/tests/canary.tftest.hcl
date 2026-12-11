variables {
  name = "example-test"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "lambda/example-test-api/0123abcd.zip"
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

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_data {
  target = data.aws_lambda_function.api_live
  values = {
    version = "$LATEST"
  }
}

run "canaries_are_off_by_default_and_create_nothing" {
  command = plan

  assert {
    condition = (
      length(aws_codedeploy_app.canary) == 0 &&
      length(aws_codedeploy_deployment_group.canary) == 0 &&
      length(aws_codedeploy_deployment_config.canary) == 0 &&
      length(aws_iam_role.canary) == 0 &&
      length(aws_iam_role_policy.canary) == 0 &&
      length(aws_cloudwatch_metric_alarm.canary_errors) == 0 &&
      length(aws_cloudwatch_metric_alarm.canary_latency) == 0
    )
    error_message = "With canary_enabled off the module must create no canary resource, so existing plans do not change."
  }

  assert {
    condition     = output.canary == null
    error_message = "The canary output must be null when canary_enabled is off."
  }

  assert {
    condition     = !strcontains(output.deploy_policy_json, "codedeploy")
    error_message = "deploy_policy_json must grant nothing on CodeDeploy when canary_enabled is off."
  }

  assert {
    condition     = length(jsondecode(output.deploy_policy_json).Statement) == 3
    error_message = "deploy_policy_json must keep exactly its three statements when canary_enabled is off."
  }
}

run "opting_in_creates_a_ten_percent_canary_that_rolls_back_on_alarm" {
  command = plan

  variables {
    canary_enabled = true
  }

  assert {
    condition     = aws_codedeploy_app.canary[0].name == "example-test-api" && aws_codedeploy_app.canary[0].compute_platform == "Lambda"
    error_message = "The CodeDeploy application must be a Lambda application named after the API function."
  }

  assert {
    condition = (
      aws_codedeploy_deployment_config.canary[0].deployment_config_name == "example-test-api-canary-10pct-5min" &&
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].type == "TimeBasedCanary" &&
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_canary[0].percentage == 10 &&
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_canary[0].interval == 5 &&
      length(aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_linear) == 0
    )
    error_message = "The default deployment config must shift 10% for 5 minutes, then the rest."
  }

  assert {
    condition = (
      aws_codedeploy_deployment_group.canary[0].deployment_group_name == "live" &&
      aws_codedeploy_deployment_group.canary[0].deployment_style[0].deployment_type == "BLUE_GREEN" &&
      aws_codedeploy_deployment_group.canary[0].deployment_style[0].deployment_option == "WITH_TRAFFIC_CONTROL"
    )
    error_message = "The deployment group must be a traffic-controlled blue/green group named after the alias."
  }

  assert {
    condition = (
      aws_codedeploy_deployment_group.canary[0].alarm_configuration[0].enabled &&
      toset(aws_codedeploy_deployment_group.canary[0].alarm_configuration[0].alarms) == toset(["example-test-api-live-canary-errors", "example-test-api-live-canary-p99"])
    )
    error_message = "The deployment group must watch the error rate and p99 alarms."
  }

  assert {
    condition = (
      aws_codedeploy_deployment_group.canary[0].auto_rollback_configuration[0].enabled &&
      contains(aws_codedeploy_deployment_group.canary[0].auto_rollback_configuration[0].events, "DEPLOYMENT_STOP_ON_ALARM")
    )
    error_message = "The deployment group must roll back when an alarm stops the deployment."
  }

  assert {
    condition = alltrue([
      for q in aws_cloudwatch_metric_alarm.canary_errors[0].metric_query : q.expression != null && q.expression != "" || q.metric[0].dimensions["Resource"] == "example-test-api:live"
    ])
    error_message = "The error rate alarm must read the alias's own metrics."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.canary_errors[0].threshold == 5 &&
      aws_cloudwatch_metric_alarm.canary_latency[0].threshold == 10000 &&
      aws_cloudwatch_metric_alarm.canary_latency[0].extended_statistic == "p99" &&
      aws_cloudwatch_metric_alarm.canary_latency[0].dimensions["Resource"] == "example-test-api:live" &&
      length(coalesce(aws_cloudwatch_metric_alarm.canary_errors[0].alarm_actions, [])) == 0
    )
    error_message = "The alarms must default to a 5% error rate and a 10 s p99 on the alias, with no actions of their own."
  }

  assert {
    condition     = aws_iam_role.canary[0].name == "example-test-canary" && strcontains(aws_iam_role.canary[0].assume_role_policy, "codedeploy.amazonaws.com")
    error_message = "The CodeDeploy service role must be <name>-canary, assumable by CodeDeploy."
  }

  assert {
    condition = contains(
      one([for s in jsondecode(aws_iam_role_policy.canary[0].policy).Statement : s.Resource if s.Sid == "ShiftAliasTraffic"]),
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-api:live",
    )
    error_message = "The CodeDeploy role must be able to update the API alias."
  }

  assert {
    condition = toset(one([for s in jsondecode(output.deploy_policy_json).Statement : s.Resource if s.Sid == "RunCanaryDeployments"])) == toset([
      "arn:aws:codedeploy:us-west-2:123456789012:application:example-test-api",
      "arn:aws:codedeploy:us-west-2:123456789012:deploymentgroup:example-test-api/live",
      "arn:aws:codedeploy:us-west-2:123456789012:deploymentconfig:example-test-api-canary-10pct-5min",
    ])
    error_message = "deploy_policy_json must let the deploy job run deployments in the canary's application, group and config only."
  }

  assert {
    condition = (
      output.canary.application_name == "example-test-api" &&
      output.canary.deployment_group_name == "live" &&
      output.canary.function_name == "example-test-api" &&
      output.canary.alias_name == "live"
    )
    error_message = "The canary output must name the application, group, function and alias the deploy job uses."
  }
}

run "linear_steps_latency_off_and_extra_alarms" {
  command = plan

  variables {
    canary_enabled = true
    canary_steps = {
      type             = "linear"
      percentage       = 25
      interval_minutes = 2
    }
    canary_alarm_thresholds = {
      p99_alarm = false
    }
    canary_alarm_names = ["example-test-http-api-5xx"]
  }

  assert {
    condition = (
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].type == "TimeBasedLinear" &&
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_linear[0].percentage == 25 &&
      aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_linear[0].interval == 2 &&
      length(aws_codedeploy_deployment_config.canary[0].traffic_routing_config[0].time_based_canary) == 0
    )
    error_message = "A linear canary must shift 25% every 2 minutes."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.canary_latency) == 0
    error_message = "p99_alarm false must create no latency alarm."
  }

  assert {
    condition     = toset(aws_codedeploy_deployment_group.canary[0].alarm_configuration[0].alarms) == toset(["example-test-api-live-canary-errors", "example-test-http-api-5xx"])
    error_message = "The group must watch the error alarm and every alarm in canary_alarm_names."
  }
}

run "the_ci_managed_alias_ignores_the_weights_a_deployment_sets" {
  command = plan

  variables {
    canary_enabled = true
  }

  assert {
    condition     = length(aws_lambda_alias.ci_managed["api/live"].routing_config) == 0
    error_message = "The alias must start with no routing config; CodeDeploy sets weights during a deployment and Terraform ignores them."
  }
}

run "terraform_delivery_refuses_canaries" {
  command = plan

  variables {
    code_delivery  = "terraform"
    canary_enabled = true
  }

  expect_failures = [var.canary_enabled]
}

run "a_fractional_or_out_of_range_step_is_refused" {
  command = plan

  variables {
    canary_steps = {
      percentage       = 100
      interval_minutes = 1.5
    }
  }

  expect_failures = [var.canary_steps, var.canary_steps]
}

run "an_unknown_step_type_is_refused" {
  command = plan

  variables {
    canary_steps = {
      type = "all_at_once"
    }
  }

  expect_failures = [var.canary_steps]
}

run "a_bad_alarm_period_is_refused" {
  command = plan

  variables {
    canary_alarm_thresholds = {
      period_seconds = 45
    }
  }

  expect_failures = [var.canary_alarm_thresholds]
}

run "more_than_eight_extra_alarms_are_refused" {
  command = plan

  variables {
    canary_alarm_names = ["a", "b", "c", "d", "e", "f", "g", "h", "i"]
  }

  expect_failures = [var.canary_alarm_names]
}
