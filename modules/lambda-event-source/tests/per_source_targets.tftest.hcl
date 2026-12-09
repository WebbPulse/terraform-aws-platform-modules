mock_provider "aws" {}

variables {
  function_name            = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"
  role_name                = "example-staging-worker"
  function_timeout_seconds = 30

  event_sources = {
    jobs = {
      source_arn                       = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
      function_qualifier               = "jobs"
      queue_visibility_timeout_seconds = 180
    }
    users = {
      source_arn         = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
      function_qualifier = "users"
    }
  }
}

run "each_source_qualifies_the_call_function_with_its_own_alias" {
  command = plan

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:jobs"
    error_message = "A per-source function_qualifier must be appended to the call's function_name, so one call wires a worker that dispatches by alias."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:users"
    error_message = "Each source must get its own alias, not the first source's."
  }

  assert {
    condition = output.function_targets == {
      jobs  = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:jobs"
      users = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:users"
    }
    error_message = "function_targets must report the target each mapping was given."
  }

  assert {
    condition     = output.function_target == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"
    error_message = "function_target must stay the call-level target."
  }

  assert {
    condition     = aws_iam_role_policy.this["jobs"].name == "event-source-jobs" && aws_iam_role_policy.this["users"].name == "event-source-users"
    error_message = "A per-source target must not change the policy names, which key the policies in state."
  }
}

run "a_source_without_a_target_falls_back_to_the_call" {
  command = plan

  variables {
    function_qualifier = "live"

    event_sources = {
      jobs = {
        source_arn = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
      }
      users = {
        source_arn         = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
        function_qualifier = "users"
      }
    }
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
    error_message = "A source with neither field set must invoke the call's function_name and function_qualifier, the exact value it had before per-source targets existed."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:users"
    error_message = "A per-source function_qualifier must override the call's."
  }
}

run "a_source_function_name_overrides_the_call" {
  command = plan

  variables {
    event_sources = {
      jobs = {
        source_arn    = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_name = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:jobs"
      }
      users = {
        source_arn         = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
        function_name      = "example-staging-worker"
        function_qualifier = "users"
      }
    }
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["jobs"].function_name == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:jobs"
    error_message = "A per-source function_name with no qualifier must reach the mapping unchanged."
  }

  assert {
    condition     = aws_lambda_event_source_mapping.this["users"].function_name == "example-staging-worker:users"
    error_message = "A per-source function_name and function_qualifier must combine as name:qualifier."
  }
}

run "an_empty_source_function_name_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = {
        source_arn    = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_name = ""
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_malformed_source_qualifier_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = {
        source_arn         = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_qualifier = "live:v2"
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_source_qualifier_on_a_source_alias_arn_is_rejected" {
  command = plan

  variables {
    event_sources = {
      jobs = {
        source_arn         = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_name      = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"
        function_qualifier = "jobs"
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_source_qualifier_on_a_call_alias_arn_is_rejected" {
  command = plan

  variables {
    function_name = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:live"

    event_sources = {
      jobs = {
        source_arn         = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_qualifier = "jobs"
      }
    }
  }

  expect_failures = [var.event_sources]
}

run "a_call_qualifier_on_a_source_alias_arn_is_rejected" {
  command = plan

  variables {
    function_qualifier = "live"

    event_sources = {
      jobs = {
        source_arn    = "arn:aws:sqs:us-west-2:123456789012:example-staging-jobs"
        function_name = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:jobs"
      }
    }
  }

  expect_failures = [var.event_sources]
}
