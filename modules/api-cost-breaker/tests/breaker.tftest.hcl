mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }

  mock_data "aws_region" {
    defaults = { region = "us-west-2" }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/example-api-cost-breaker" }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:123456789012:parameter/example/api-cost-breaker/state" }
  }

  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/example-api-cost-breaker" }
  }

  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:us-west-2:123456789012:function:example-api-cost-breaker" }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:us-west-2:123456789012:rule/example-api-cost-breaker" }
  }

  mock_resource "aws_cloudwatch_metric_alarm" {
    defaults = { arn = "arn:aws:cloudwatch:us-west-2:123456789012:alarm:example-api-cost-breaker-trip" }
  }
}

variables {
  name                   = "example"
  api_id                 = "abc123"
  alarm_topic_arn        = "arn:aws:sns:us-west-2:123456789012:alarms"
  throttling_rate_limit  = 150
  throttling_burst_limit = 300
  monthly_request_limit  = 1000000
  route_settings = {
    "GET /reports" = { throttling_rate_limit = 5, detailed_metrics_enabled = true }
  }
  protected_routes = {
    "POST /hooks" = { throttling_rate_limit = 10, throttling_burst_limit = 500 }
  }
}

run "a_new_breaker_is_open_and_passes_the_normal_limits_through" {
  command = apply

  assert {
    condition     = output.mode == "open" && output.throttling_rate_limit == 150 && output.throttling_burst_limit == 300
    error_message = "A new breaker must hand the stage the normal default limits."
  }

  assert {
    condition     = output.route_settings["POST /hooks"].throttling_rate_limit == 150 && output.route_settings["POST /hooks"].throttling_burst_limit == 300
    error_message = "A protected route without its own normal setting must inherit the default while open."
  }

  assert {
    condition     = output.route_settings["GET /reports"].throttling_rate_limit == 5 && output.route_settings["GET /reports"].throttling_burst_limit == 300 && output.route_settings["GET /reports"].detailed_metrics_enabled
    error_message = "A route setting must keep its own values and inherit the omitted ones."
  }
}

run "the_role_reaches_only_its_own_api" {
  command = apply

  assert {
    condition = toset(one([
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : s.Resource if contains(s.Action, "apigateway:PATCH")
      ])) == toset([
      "arn:aws:apigateway:us-west-2::/apis/abc123/stages/$default",
      "arn:aws:apigateway:us-west-2::/apis/abc123/stages/%24default",
    ])
    error_message = "The role must be able to change this API's stage and nothing else."
  }

  assert {
    condition = [
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : s.Action if s.Resource == "*"
    ] == [["cloudwatch:GetMetricData"]]
    error_message = "Only GetMetricData, which has no resource level permission, may be granted on everything."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : alltrue([for action in s.Action : !strcontains(action, "*")])
    ])
    error_message = "No statement may use an action wildcard."
  }
}

run "the_function_gets_both_sets_of_limits" {
  command = apply

  assert {
    condition     = jsondecode(aws_lambda_function.this.environment[0].variables.NORMAL_LIMITS).default.rate == 150
    error_message = "NORMAL_LIMITS must carry the open limits."
  }

  assert {
    condition = jsondecode(aws_lambda_function.this.environment[0].variables.CLOSED_LIMITS) == {
      default = { burst = 0, rate = 0 }
      routes = {
        "GET /reports" = { burst = 0, rate = 0 }
        "POST /hooks"  = { burst = 500, rate = 10 }
      }
    }
    error_message = "CLOSED_LIMITS must zero everything but the protected routes."
  }

  assert {
    condition     = aws_lambda_function_event_invoke_config.this.maximum_retry_attempts == 0
    error_message = "A failed run must not be retried over the next one."
  }
}

run "only_one_invocation_runs_at_a_time" {
  command = apply

  assert {
    condition     = aws_lambda_function.this.reserved_concurrent_executions == 1
    error_message = "One reserved execution keeps the breaker running during a flood and stops two runs overlapping."
  }
}

run "the_alarms_follow_the_trip_points" {
  command = apply

  assert {
    condition     = aws_cloudwatch_metric_alarm.trip["fast"].threshold == 15000 && aws_cloudwatch_metric_alarm.trip["sustained"].threshold == 25000
    error_message = "The default trip points must be 15,000 in one minute and 25,000 in five."
  }

  assert {
    condition     = alltrue([for alarm in aws_cloudwatch_metric_alarm.trip : alarm.alarm_actions == toset([var.alarm_topic_arn]) && length(alarm.metric_query) == 1])
    error_message = "Each trip alarm must watch one series on an HTTP API and go to the existing topic."
  }

  assert {
    condition     = length(output.alarm_names) == 4 && aws_cloudwatch_metric_alarm.stalled.treat_missing_data == "breaching"
    error_message = "A breaker that stops running must raise an alarm."
  }
}

run "a_websocket_api_sums_connects_and_messages" {
  command = apply

  variables {
    protocol_type    = "WEBSOCKET"
    stage_name       = "production"
    route_settings   = {}
    protected_routes = {}
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.trip["fast"].metric_query) == 3
    error_message = "A WebSocket trip alarm must add its two counts."
  }

  assert {
    condition     = output.route_settings == {}
    error_message = "With no route settings the stage must get none."
  }
}

run "a_topic_that_is_not_an_sns_arn_is_refused" {
  command = plan

  variables {
    alarm_topic_arn = "alarms"
  }

  expect_failures = [var.alarm_topic_arn]
}

run "a_protected_route_needs_a_limit" {
  command = plan

  variables {
    protected_routes = { "POST /hooks" = { throttling_rate_limit = 0, throttling_burst_limit = 1 } }
  }

  expect_failures = [var.protected_routes]
}

run "an_empty_cooldown_list_is_refused" {
  command = plan

  variables {
    cooldown_minutes = []
  }

  expect_failures = [var.cooldown_minutes]
}

run "warning_percentages_reach_the_function" {
  command = plan

  variables {
    warning_percentages = [50, 70]
  }

  assert {
    condition     = jsondecode(aws_lambda_function.this.environment[0].variables.WARNING_PERCENTAGES) == [50, 70]
    error_message = "warning_percentages must reach the function."
  }
}

run "refuses_a_warning_at_the_limit_itself" {
  command = plan

  variables {
    warning_percentages = [50, 100]
  }

  expect_failures = [var.warning_percentages]
}

run "reopen_generation_reaches_the_function" {
  command = plan

  variables {
    reopen_generation = 3
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables.REOPEN_GENERATION == "3"
    error_message = "reopen_generation must reach the function as a plain whole number."
  }
}

run "refuses_a_negative_reopen_generation" {
  command = plan

  variables {
    reopen_generation = -1
  }

  expect_failures = [var.reopen_generation]
}
