mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }

  mock_data "aws_region" {
    defaults = { region = "us-west-2" }
  }

  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/example-s3-download-cutoff-deny" }
  }

  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/example-s3-download-cutoff" }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:123456789012:parameter/example/s3-download-cutoff/state" }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/example-s3-download-cutoff" }
  }

  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:us-west-2:123456789012:function:example-s3-download-cutoff" }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:us-west-2:123456789012:rule/example-s3-download-cutoff" }
  }
}

variables {
  name        = "example"
  bucket_name = "example-files"
  reader_role_arns = [
    "arn:aws:iam::123456789012:role/example-api",
    "arn:aws:iam::123456789012:role/service/example-worker",
  ]
  alarm_topic_arn = "arn:aws:sns:us-west-2:123456789012:alarms"
}

run "the_block_refuses_only_signed_downloads_from_one_bucket" {
  command = apply

  assert {
    condition = jsondecode(aws_iam_policy.deny_signed_downloads.policy).Statement == [{
      Sid       = "DenySignedDownloads"
      Effect    = "Deny"
      Action    = ["s3:GetObject", "s3:GetObjectVersion"]
      Resource  = "arn:aws:s3:::example-files/*"
      Condition = { StringEquals = { "s3:authType" = "REST-QUERY-STRING" } }
    }]
    error_message = "Uploads, header-signed reads and other buckets must stay outside the deny."
  }
}

run "the_role_can_change_only_this_block_on_the_listed_roles" {
  command = apply

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : s if anytrue([for a in s.Action : startswith(a, "iam:")])
      ]) == jsonencode([
      {
        Sid       = "ChangeOnlyTheBlock"
        Effect    = "Allow"
        Action    = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
        Resource  = var.reader_role_arns
        Condition = { ArnEquals = { "iam:PolicyARN" = "arn:aws:iam::123456789012:policy/example-s3-download-cutoff-deny" } }
      },
      {
        Sid      = "SeeWhereTheBlockIs"
        Effect   = "Allow"
        Action   = ["iam:ListEntitiesForPolicy"]
        Resource = "arn:aws:iam::123456789012:policy/example-s3-download-cutoff-deny"
      },
    ])
    error_message = "The function may attach and detach only its own policy, only on the listed roles."
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : s if anytrue([for a in s.Action : startswith(a, "cloudtrail:")])
      ]) == jsonencode([{
        Sid      = "StartAndStopOwnTrail"
        Effect   = "Allow"
        Action   = ["cloudtrail:GetTrailStatus", "cloudtrail:StartLogging", "cloudtrail:StopLogging"]
        Resource = "arn:aws:cloudtrail:us-west-2:123456789012:trail/example-s3-download-cutoff"
    }])
    error_message = "The function may start and stop only its own trail."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : !contains(flatten([s.Resource]), "*")
    ])
    error_message = "Nothing may be granted on everything."
  }

  assert {
    condition = [
      for s in jsondecode(aws_iam_role_policy.this.policy).Statement : s.Resource
      if contains(s.Action, "s3:GetObject") && strcontains(jsonencode(s.Resource), ":example-files")
    ] == ["arn:aws:s3:::example-files/.s3-download-cutoff/probe"]
    error_message = "In the watched bucket the function may read only its test object."
  }
}

run "the_trail_records_only_reads_of_this_bucket_by_the_listed_roles" {
  command = apply

  assert {
    condition = jsonencode({
      for f in one(aws_cloudtrail.downloads.advanced_event_selector).field_selector :
      f.field => concat(f.equals == null ? [] : f.equals, f.starts_with == null ? [] : f.starts_with)
      }) == jsonencode({
      "eventCategory"  = ["Data"]
      "resources.type" = ["AWS::S3::Object"]
      "resources.ARN"  = ["arn:aws:s3:::example-files/"]
      "eventSource"    = ["s3.amazonaws.com"]
      "eventName"      = ["GetObject"]
      "userIdentity.arn" = [
        "arn:aws:sts::123456789012:assumed-role/example-api/",
        "arn:aws:sts::123456789012:assumed-role/example-worker/",
        "arn:aws:sts::123456789012:assumed-role/example-s3-download-cutoff/",
      ]
    })
    error_message = "Every recorded event is billed, so the trail must stay this narrow. The log bucket must stay outside it."
  }

  assert {
    condition     = !aws_cloudtrail.downloads.is_multi_region_trail && !aws_cloudtrail.downloads.include_global_service_events
    error_message = "The trail must record nothing but the selected reads."
  }
}

run "the_log_bucket_is_private_and_short_lived" {
  command = apply

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.logs.block_public_acls,
      aws_s3_bucket_public_access_block.logs.block_public_policy,
      aws_s3_bucket_public_access_block.logs.ignore_public_acls,
      aws_s3_bucket_public_access_block.logs.restrict_public_buckets,
    ])
    error_message = "The logs hold IP addresses and object keys, so the bucket must never be public."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.logs.rule[0].expiration[0].days == 7
    error_message = "Logs must expire after a week unless told otherwise."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_s3_bucket_policy.logs.policy).Statement :
      s.Principal == { Service = "cloudtrail.amazonaws.com" } && s.Condition.StringEquals["aws:SourceArn"] == "arn:aws:cloudtrail:us-west-2:123456789012:trail/example-s3-download-cutoff"
      if s.Effect == "Allow"
    ])
    error_message = "Only this trail may use the bucket through its policy."
  }
}

run "the_function_gets_role_names_limits_and_the_generation" {
  command = apply

  variables {
    reopen_generation = 3
    limits            = { bytes_per_day = 1000 }
  }

  assert {
    condition     = jsondecode(aws_lambda_function.this.environment[0].variables.ROLE_NAMES) == ["example-api", "example-worker"]
    error_message = "IAM calls need role names without their path."
  }

  assert {
    condition = jsondecode(aws_lambda_function.this.environment[0].variables.LIMITS) == {
      bytes_per_5_minutes    = 10000000000
      bytes_per_day          = 1000
      requests_per_5_minutes = 200000
      requests_per_day       = 200000
    }
    error_message = "A limit that is set must apply and the others must keep their defaults."
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables.REOPEN_GENERATION == "3" && aws_lambda_function.this.reserved_concurrent_executions == 1
    error_message = "The function must see the generation and never overlap itself."
  }
}

run "one_alarm_covers_failed_and_missing_runs" {
  command = apply

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.failing.alarm_actions == toset([var.alarm_topic_arn]) &&
      aws_cloudwatch_metric_alarm.failing.threshold == 1 &&
      aws_cloudwatch_metric_alarm.failing.treat_missing_data == "breaching"
    )
    error_message = "A single failed run, or no runs at all, must reach the topic."
  }
}

run "a_wildcard_role_is_refused" {
  command = plan

  variables {
    reader_role_arns = ["arn:aws:iam::123456789012:role/example-*"]
  }

  expect_failures = [var.reader_role_arns]
}

run "a_zero_limit_is_refused" {
  command = plan

  variables {
    limits = { bytes_per_day = 0 }
  }

  expect_failures = [var.limits]
}

run "a_fractional_generation_is_refused" {
  command = plan

  variables {
    reopen_generation = 1.5
  }

  expect_failures = [var.reopen_generation]
}

run "a_one_day_retention_is_refused" {
  command = plan

  variables {
    log_retention_days = 1
  }

  expect_failures = [var.log_retention_days]
}
