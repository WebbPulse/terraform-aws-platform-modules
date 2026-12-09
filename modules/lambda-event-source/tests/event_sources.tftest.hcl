mock_provider "aws" {}

variables {
  function_name = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
  role_name     = "example-staging-worker"

  event_sources = {
    jobs = {
      source_arn          = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
      maximum_concurrency = 5
    }
    users = {
      source_arn                 = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
      filter_patterns            = ["{\"eventName\":[\"REMOVE\"]}"]
      on_failure_destination_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-users-dlq"
    }
  }
}

run "one_call_creates_a_mapping_and_a_policy_per_entry" {
  command = plan

  assert {
    condition     = keys(aws_lambda_event_source_mapping.this) == ["jobs", "users"] && keys(aws_iam_role_policy.this) == ["jobs", "users"]
    error_message = "Each event_sources entry must create exactly one mapping and one inline policy."
  }

  assert {
    condition     = alltrue([for mapping in aws_lambda_event_source_mapping.this : mapping.function_name == var.function_name])
    error_message = "Every mapping must target the alias ARN exactly as given."
  }

  assert {
    condition     = aws_iam_role_policy.this["jobs"].name == "event-source-jobs" && aws_iam_role_policy.this["jobs"].role == "example-staging-worker"
    error_message = "The policy must be named after its key and attached to role_name."
  }

  assert {
    condition     = output.source_types == { jobs = "sqs", users = "dynamodb" }
    error_message = "The source type must follow from the ARN."
  }
}

run "an_sqs_source_gets_the_sqs_defaults" {
  command = plan

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].batch_size == 10
    error_message = "An SQS mapping defaults to batches of 10, the largest that needs no batching window."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].function_response_types == toset(["ReportBatchItemFailures"])
    error_message = "Partial batch responses must be on by default, or one failed message redelivers the whole batch."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].scaling_config[0].maximum_concurrency == 5
    error_message = "maximum_concurrency must reach scaling_config, which is the recommended cap on an SQS consumer."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].starting_position == null && local.event_sources["jobs"].maximum_retry_attempts == null && aws_lambda_event_source_mapping.this["jobs"].bisect_batch_on_function_error == null
    error_message = "An SQS mapping must not be sent stream-only settings; CreateEventSourceMapping rejects them."
  }

  assert {
    condition     = toset(jsondecode(local.policy_json["jobs"]).Statement[0].Action) == toset(["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"])
    error_message = "An SQS source needs exactly the three poller actions."
  }

  assert {
    condition     = jsondecode(local.policy_json["jobs"]).Statement[0].Resource == ["arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"]
    error_message = "The read grant must name the queue alone."
  }

  assert {
    condition     = length(jsondecode(local.policy_json["jobs"]).Statement) == 1
    error_message = "With no key and no destination the policy must carry the read statement alone."
  }
}

run "a_stream_source_gets_the_stream_defaults" {
  command = plan

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].starting_position == "LATEST"
    error_message = "A stream mapping must default to LATEST so a first apply replays nothing."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].batch_size == 100
    error_message = "A stream mapping defaults to batches of 100, the service default for streams."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].bisect_batch_on_function_error
    error_message = "Bisection must default on so one poison record does not fail its whole batch."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].maximum_retry_attempts == 10
    error_message = "Retries must default to a bound, or a poison record stalls its shard until it expires."
  }

  assert {
    condition     = jsondecode(tolist(aws_lambda_event_source_mapping.this["users"].filter_criteria[0].filter)[0].pattern).eventName == ["REMOVE"]
    error_message = "A filter pattern must reach the mapping unchanged."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].destination_config[0].on_failure[0].destination_arn == "arn:aws:sqs:us-west-2:123456789012:example-staging-users-dlq"
    error_message = "The on failure destination must reach the mapping."
  }

  assert {
    condition     = length(aws_lambda_event_source_mapping.this["users"].scaling_config) == 0
    error_message = "A stream mapping has no scaling_config."
  }

  assert {
    condition     = toset(jsondecode(local.policy_json["users"]).Statement[0].Action) == toset(["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator", "dynamodb:ListStreams"])
    error_message = "A DynamoDB stream needs the four stream read actions."
  }

  assert {
    condition = jsondecode(local.policy_json["users"]).Statement[1] == {
      Sid      = "SendDiscardedBatchesToTheDestination"
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = ["arn:aws:sqs:us-west-2:123456789012:example-staging-users-dlq"]
    }
    error_message = "An SQS destination must be granted sqs:SendMessage on that queue alone."
  }
}

run "stream_tuning_reaches_the_mapping" {
  command = plan

  variables {
    event_sources = {
      events = {
        source_arn                         = "arn:aws:kinesis:us-west-2:123456789012:stream/example-staging-events"
        starting_position                  = "AT_TIMESTAMP"
        starting_position_timestamp        = "2026-12-01T00:00:00Z"
        batch_size                         = 500
        maximum_batching_window_in_seconds = 10
        bisect_batch_on_function_error     = false
        maximum_retry_attempts             = 3
        maximum_record_age_in_seconds      = 3600
        parallelization_factor             = 4
        tumbling_window_in_seconds         = 60
        function_response_types            = []
        kms_key_arn                        = "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"
        on_failure_destination_arn         = "arn:aws:sns:us-west-2:123456789012:example-staging-failures"
      }
    }
  }

  assert {
    condition = (
      aws_lambda_event_source_mapping.this["events"].starting_position == "AT_TIMESTAMP" &&
      aws_lambda_event_source_mapping.this["events"].batch_size == 500 &&
      aws_lambda_event_source_mapping.this["events"].maximum_batching_window_in_seconds == 10 &&
      !aws_lambda_event_source_mapping.this["events"].bisect_batch_on_function_error &&
      aws_lambda_event_source_mapping.this["events"].maximum_retry_attempts == 3 &&
      aws_lambda_event_source_mapping.this["events"].maximum_record_age_in_seconds == 3600 &&
      aws_lambda_event_source_mapping.this["events"].parallelization_factor == 4 &&
      aws_lambda_event_source_mapping.this["events"].tumbling_window_in_seconds == 60
    )
    error_message = "Every stream setting given must reach the mapping unchanged."
  }

  assert {
    condition     = length(aws_lambda_event_source_mapping.this["events"].function_response_types) == 0
    error_message = "An empty function_response_types must turn partial batch responses off."
  }

  assert {
    condition     = contains(jsondecode(local.policy_json["events"]).Statement[0].Action, "kinesis:ListShards") && contains(jsondecode(local.policy_json["events"]).Statement[0].Action, "kinesis:GetRecords")
    error_message = "A Kinesis stream needs the Kinesis read actions."
  }

  assert {
    condition     = jsondecode(local.policy_json["events"]).Statement[1].Action == ["kms:Decrypt"] && jsondecode(local.policy_json["events"]).Statement[2].Action == ["sns:Publish"]
    error_message = "A key must be granted kms:Decrypt and an SNS destination sns:Publish."
  }
}

run "a_name_and_a_qualifier_target_the_alias" {
  command = plan

  variables {
    function_name      = "example-staging-worker"
    function_qualifier = "live"
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].function_name == "example-staging-worker:live" && output.function_target == "example-staging-worker:live"
    error_message = "A qualifier must be appended as name:qualifier."
  }
}

run "attach_role_policies_off_creates_no_policies" {
  command = plan

  variables {
    role_name            = null
    attach_role_policies = false
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0 && length(aws_lambda_event_source_mapping.this) == 2
    error_message = "With attach_role_policies off the mappings must still be created and no policy attached."
  }

  assert {
    condition     = length(output.policy_json) == 2
    error_message = "The policy documents must still be output for the consumer to attach."
  }
}

run "a_large_sqs_batch_without_a_window_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", batch_size = 100 }
    }
  }

  expect_failures = [var.event_sources]
}

run "maximum_concurrency_on_a_stream_is_rejected" {
  command = plan

  variables {
    event_sources = {
      users = {
        source_arn          = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
        maximum_concurrency = 5
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "maximum_concurrency_below_two_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", maximum_concurrency = 1 }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_stream_setting_on_sqs_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", parallelization_factor = 2 }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_table_arn_is_rejected" {
  command = plan

  variables {
    event_sources = {
      users = { source_arn = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users" }
    }
  }

  expect_failures = [var.event_sources]
}

run "at_timestamp_on_dynamodb_is_rejected" {
  command = plan

  variables {
    event_sources = {
      users = {
        source_arn                  = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
        starting_position           = "AT_TIMESTAMP"
        starting_position_timestamp = "2026-12-01T00:00:00Z"
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_non_json_filter_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", filter_patterns = ["eventName=REMOVE"] }
    }
  }

  expect_failures = [var.event_sources]
}

run "parallelization_above_ten_is_rejected" {
  command = plan

  variables {
    event_sources = {
      events = { source_arn = "arn:aws:kinesis:us-west-2:123456789012:stream/example-staging-events", parallelization_factor = 11 }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_qualifier_on_an_alias_arn_is_rejected" {
  command = plan

  variables {
    function_qualifier = "live"
  }

  expect_failures = [var.function_qualifier]
}

run "a_missing_role_name_is_rejected" {
  command = plan

  variables {
    role_name = null
  }

  expect_failures = [var.role_name]
}

run "an_empty_map_is_rejected" {
  command = plan

  variables {
    event_sources = {}
  }

  expect_failures = [var.event_sources]
}

run "each_queue_is_checked_against_six_times_the_function_timeout_by_default" {
  command = plan

  variables {
    function_timeout_seconds = 180
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", queue_visibility_timeout_seconds = 900 }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_queue_at_six_times_the_function_timeout_plans" {
  command = plan

  variables {
    function_timeout_seconds = 180
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", queue_visibility_timeout_seconds = 1080 }
    }
  }

  assert {
    condition     = keys(aws_lambda_event_source_mapping.this) == ["jobs"]
    error_message = "A visibility timeout of six times the function timeout must pass the check."
  }
}

run "one_mapping_can_lower_its_multiplier_while_the_others_keep_six" {
  command = plan

  variables {
    function_timeout_seconds = 180
    event_sources = {
      quick = {
        source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-quick"
        queue_visibility_timeout_seconds = 180
        minimum_visibility_multiplier    = 1
      }
      long = {
        source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-long"
        queue_visibility_timeout_seconds = 1080
      }
    }
  }

  assert {
    condition     = keys(aws_lambda_event_source_mapping.this) == ["long", "quick"]
    error_message = "A per-mapping multiplier must relax the check for that queue only."
  }
}

run "the_override_does_not_leak_to_other_mappings" {
  command = plan

  variables {
    function_timeout_seconds = 180
    event_sources = {
      quick = {
        source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-quick"
        queue_visibility_timeout_seconds = 180
        minimum_visibility_multiplier    = 1
      }
      other = {
        source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-other"
        queue_visibility_timeout_seconds = 180
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_multiplier_under_one_is_refused" {
  command = plan

  variables {
    function_timeout_seconds = 180
    event_sources = {
      jobs = {
        source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        queue_visibility_timeout_seconds = 180
        minimum_visibility_multiplier    = 0.5
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "visibility_settings_on_a_stream_are_refused" {
  command = plan

  variables {
    event_sources = {
      users = {
        source_arn                       = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
        queue_visibility_timeout_seconds = 900
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "without_a_function_timeout_the_check_is_skipped" {
  command = plan

  variables {
    event_sources = {
      jobs = { source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs", queue_visibility_timeout_seconds = 30 }
    }
  }

  assert {
    condition     = keys(aws_lambda_event_source_mapping.this) == ["jobs"]
    error_message = "With function_timeout_seconds null there is nothing to check against."
  }
}
