resource "aws_lambda_event_source_mapping" "this" {
  for_each = local.event_sources

  event_source_arn = each.value.source_arn
  function_name    = local.function_targets[each.key]
  enabled          = each.value.enabled

  batch_size                         = each.value.batch_size
  maximum_batching_window_in_seconds = each.value.maximum_batching_window_in_seconds
  function_response_types            = each.value.function_response_types

  starting_position              = each.value.starting_position
  starting_position_timestamp    = each.value.starting_position_timestamp
  bisect_batch_on_function_error = each.value.bisect_batch_on_function_error
  maximum_retry_attempts         = each.value.maximum_retry_attempts
  maximum_record_age_in_seconds  = each.value.maximum_record_age_in_seconds
  parallelization_factor         = each.value.parallelization_factor
  tumbling_window_in_seconds     = each.value.tumbling_window_in_seconds

  dynamic "filter_criteria" {
    for_each = length(each.value.filter_patterns) > 0 ? [each.value.filter_patterns] : []

    content {
      dynamic "filter" {
        for_each = filter_criteria.value

        content {
          pattern = filter.value
        }
      }
    }
  }

  dynamic "scaling_config" {
    for_each = each.value.maximum_concurrency == null ? [] : [each.value.maximum_concurrency]

    content {
      maximum_concurrency = scaling_config.value
    }
  }

  dynamic "destination_config" {
    for_each = each.value.on_failure_destination_arn == null ? [] : [each.value.on_failure_destination_arn]

    content {
      on_failure {
        destination_arn = destination_config.value
      }
    }
  }

  depends_on = [aws_iam_role_policy.this]
}

resource "aws_iam_role_policy" "this" {
  for_each = var.attach_role_policies ? var.event_sources : {}

  name   = "${var.policy_name_prefix}-${each.key}"
  role   = var.role_name
  policy = local.policy_json[each.key]
}
