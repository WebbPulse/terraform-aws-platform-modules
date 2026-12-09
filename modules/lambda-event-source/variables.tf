variable "function_name" {
  description = <<-EOT
    The Lambda every mapping in event_sources invokes: a bare name, an unqualified function ARN, or
    a qualified alias ARN such as the lambda-api module's worker_alias_arn. Target an alias rather
    than the unqualified function so the mappings follow each deploy instead of invoking $LATEST. To
    qualify a bare name or an unqualified ARN, set function_qualifier.
  EOT

  type = string

  validation {
    condition     = length(var.function_name) > 0
    error_message = "function_name must not be empty."
  }
}

variable "function_qualifier" {
  description = "Alias or version appended to function_name as name:qualifier. Null, the default, uses function_name exactly as given. Leave it null when function_name is already a qualified ARN."
  type        = string
  default     = null

  validation {
    condition     = var.function_qualifier == null || can(regex("^(\\$LATEST|[A-Za-z0-9_-]{1,128})$", coalesce(var.function_qualifier, "-")))
    error_message = "function_qualifier must be an alias name, a version number or $LATEST: up to 128 letters, digits, hyphens and underscores."
  }

  validation {
    condition     = var.function_qualifier == null || !can(regex(":function:[^:]+:[^:]+$", var.function_name))
    error_message = "function_name is already a qualified ARN, so function_qualifier would qualify it twice. Set one or the other."
  }
}

variable "function_timeout_seconds" {
  description = "The target function's timeout in seconds, such as a lambda-api worker's timeout. When set, every SQS mapping with queue_visibility_timeout_seconds is checked to keep that queue's visibility timeout at least its minimum_visibility_multiplier times this. Null, the default, skips the check."
  type        = number
  default     = null

  validation {
    condition     = var.function_timeout_seconds == null || try(var.function_timeout_seconds >= 1 && var.function_timeout_seconds <= 900, false)
    error_message = "function_timeout_seconds must be from 1 to 900, the Lambda timeout range."
  }
}

variable "role_name" {
  description = "Name of the target function's execution role, which is what an aws_iam_role_policy takes as its role argument, for example the <app>-worker role the lambda-api module creates. Each mapping gets one inline policy on it granting what Lambda needs to read that source, plus the send on its on failure destination when one is set. Lambda checks these during CreateEventSourceMapping, which is why the grant and the mapping live in one module and are ordered. Required when attach_role_policies is true."
  type        = string
  default     = null

  validation {
    condition     = !var.attach_role_policies || var.role_name != null
    error_message = "attach_role_policies is true but role_name is null. Pass the target function's role name, or set attach_role_policies false and attach the policy_json output yourself before the mappings are created."
  }
}

variable "attach_role_policies" {
  description = "Set false to create no role policies, leaving the policy_json output for the consumer to attach. The policies count off this boolean and the event_sources keys, never off role_name, so a role still being created in the same apply does not make the count unknown. With it false the consumer has to make sure its own grant lands before the mappings, because CreateEventSourceMapping checks the role during the create call."
  type        = bool
  default     = true
}

variable "event_sources" {
  description = <<-EOT
    The event source mappings to create, as a map of a stable key to one source's wiring. The key
    names the mapping and its inline policy (event-source-<key>) in state, so renaming one destroys
    the mapping and creates another. The source type follows from the ARN: an SQS queue, a DynamoDB
    stream or a Kinesis stream. Settings for the other kind are rejected rather than ignored.

    Every source:
      source_arn                          required: queue ARN, DynamoDB stream ARN or Kinesis stream ARN
      function_name                       the function this mapping invokes, overriding the call's
                                          function_name; null falls back to it
      function_qualifier                  alias or version appended as name:qualifier, overriding the
                                          call's function_qualifier; null falls back to it
      enabled                             whether the mapping polls, true by default
      batch_size                          records per invocation, 1 to 10000; 10 for SQS and 100 for
                                          streams when unset
      maximum_batching_window_in_seconds  how long to wait to fill a batch, 0 to 300; null leaves the
                                          service default of 0
      function_response_types             ["ReportBatchItemFailures"] by default; [] turns it off
      filter_patterns                     list of filter patterns as JSON strings, from jsonencode()
      kms_key_arn                         the source's customer managed key, granted kms:Decrypt

    SQS only:
      maximum_concurrency                 scaling_config maximum concurrency, 2 to 1000. The
                                          recommended way to cap how many concurrent invocations one
                                          queue drives, rather than reserved concurrency on the
                                          function: it throttles the poller instead of the function,
                                          so messages wait in the queue instead of failing into a
                                          throttle and burning receive counts toward the DLQ.
      queue_visibility_timeout_seconds    the queue's visibility timeout, checked against
                                          function_timeout_seconds when both are set, so a message
                                          cannot come back while its first attempt still runs
      minimum_visibility_multiplier       how many times function_timeout_seconds that visibility
                                          timeout must be, 6 by default as Lambda recommends; lower
                                          it for one queue whose messages finish well inside the
                                          timeout, never under 1

    DynamoDB and Kinesis streams only:
      starting_position                   LATEST (default), TRIM_HORIZON or, Kinesis only, AT_TIMESTAMP
      starting_position_timestamp         RFC 3339 timestamp, required with AT_TIMESTAMP
      bisect_batch_on_function_error      split a failing batch to isolate the bad record, true by default
      maximum_retry_attempts              -1 to 10000, 10 by default so a poison record cannot stall
                                          its shard until the record expires
      maximum_record_age_in_seconds       -1, or 60 to 604800; null leaves the service default of -1
      parallelization_factor              concurrent batches per shard, 1 to 10; null leaves 1
      tumbling_window_in_seconds          0 to 900; null leaves tumbling windows off
      on_failure_destination_arn          SQS queue or SNS topic that gets the record of a discarded batch

    maximum_concurrency does not exist on a stream mapping. A stream consumer's concurrency is
    shards times parallelization_factor, so it is capped with the target's reserved concurrency (the
    lambda-api module's opt-in input for its worker) plus a deliberate parallelization_factor.

    function_name and function_qualifier let one call wire a worker that dispatches by alias, one
    alias per source. Every mapping still grants role_name and is checked against
    function_timeout_seconds, so every target must be that one function or its aliases.
  EOT

  type = map(object({
    source_arn                         = string
    function_name                      = optional(string)
    function_qualifier                 = optional(string)
    enabled                            = optional(bool, true)
    batch_size                         = optional(number)
    maximum_batching_window_in_seconds = optional(number)
    function_response_types            = optional(list(string), ["ReportBatchItemFailures"])
    filter_patterns                    = optional(list(string), [])
    kms_key_arn                        = optional(string)
    maximum_concurrency                = optional(number)
    queue_visibility_timeout_seconds   = optional(number)
    minimum_visibility_multiplier      = optional(number, 6)
    starting_position                  = optional(string)
    starting_position_timestamp        = optional(string)
    bisect_batch_on_function_error     = optional(bool)
    maximum_retry_attempts             = optional(number)
    maximum_record_age_in_seconds      = optional(number)
    parallelization_factor             = optional(number)
    tumbling_window_in_seconds         = optional(number)
    on_failure_destination_arn         = optional(string)
  }))
  nullable = false

  validation {
    condition     = length(var.event_sources) > 0
    error_message = "event_sources is empty. A module call that maps nothing has nothing to do; remove it instead."
  }

  validation {
    condition = alltrue([
      for key in keys(var.event_sources) : can(regex("^[A-Za-z0-9_+=,.@-]{1,100}$", key))
    ])
    error_message = "event_sources keys become inline policy names, so each must be 1 to 100 characters of letters, digits and _+=,.@-."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.function_name != ""
    ])
    error_message = "event_sources function_name must not be empty. Leave it null to invoke the call's function_name."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.function_qualifier == null || can(regex("^(\\$LATEST|[A-Za-z0-9_-]{1,128})$", coalesce(source.function_qualifier, "-")))
    ])
    error_message = "event_sources function_qualifier must be an alias name, a version number or $LATEST: up to 128 letters, digits, hyphens and underscores."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      (source.function_name == null && source.function_qualifier == null) ||
      (source.function_qualifier == null ? var.function_qualifier : source.function_qualifier) == null ||
      !can(regex(":function:[^:]+:[^:]+$", coalesce(source.function_name, var.function_name, "-")))
    ])
    error_message = "An event_sources entry's function_name, or the call's function_name it falls back to, is already a qualified ARN, so function_qualifier, its own or the call's, would qualify it twice. Set one or the other."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      can(regex("^arn:aws[a-z-]*:sqs:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]{1,80}(\\.fifo)?$", source.source_arn)) ||
      can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[^/]+/stream/.+$", source.source_arn)) ||
      can(regex("^arn:aws[a-z-]*:kinesis:[a-z0-9-]+:[0-9]{12}:stream/[A-Za-z0-9_.-]{1,128}$", source.source_arn))
    ])
    error_message = "Every event_sources source_arn must be an SQS queue ARN, a DynamoDB stream ARN (table/<name>/stream/<label>) or a Kinesis stream ARN. A queue URL or a DynamoDB table ARN is not accepted by CreateEventSourceMapping."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.batch_size == null || (coalesce(source.batch_size, 1) >= 1 && coalesce(source.batch_size, 1) <= 10000 && floor(coalesce(source.batch_size, 1)) == coalesce(source.batch_size, 1))
    ])
    error_message = "event_sources batch_size must be a whole number from 1 to 10000."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.maximum_batching_window_in_seconds == null || (coalesce(source.maximum_batching_window_in_seconds, 0) >= 0 && coalesce(source.maximum_batching_window_in_seconds, 0) <= 300 && floor(coalesce(source.maximum_batching_window_in_seconds, 0)) == coalesce(source.maximum_batching_window_in_seconds, 0))
    ])
    error_message = "event_sources maximum_batching_window_in_seconds must be a whole number from 0 to 300."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      split(":", source.source_arn)[2] != "sqs" || coalesce(source.batch_size, 10) <= 10 || coalesce(source.maximum_batching_window_in_seconds, 0) >= 1
    ])
    error_message = "An SQS event_sources entry with batch_size above 10 must set maximum_batching_window_in_seconds to at least 1. Lambda rejects a larger SQS batch with no batching window."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      alltrue([for type in source.function_response_types : type == "ReportBatchItemFailures"])
    ])
    error_message = "event_sources function_response_types may hold only ReportBatchItemFailures, or be empty."
  }

  validation {
    condition = alltrue(flatten([
      for key, source in var.event_sources : [for pattern in source.filter_patterns : can(jsondecode(pattern))]
    ]))
    error_message = "Every event_sources filter_patterns entry must be a JSON string. Build it with jsonencode({ ... })."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/.+$", coalesce(source.kms_key_arn, "-")))
    ])
    error_message = "event_sources kms_key_arn must be a KMS key ARN (arn:aws:kms:<region>:<account>:key/<id>). An alias ARN is not accepted in an IAM policy resource for kms:Decrypt."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.maximum_concurrency == null || (
        split(":", source.source_arn)[2] == "sqs" &&
        coalesce(source.maximum_concurrency, 2) >= 2 && coalesce(source.maximum_concurrency, 2) <= 1000 &&
        floor(coalesce(source.maximum_concurrency, 2)) == coalesce(source.maximum_concurrency, 2)
      )
    ])
    error_message = "event_sources maximum_concurrency applies to SQS sources only and must be a whole number from 2 to 1000. Cap a stream consumer with the target's reserved concurrency and parallelization_factor instead."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      split(":", source.source_arn)[2] != "sqs" || alltrue([
        source.starting_position == null,
        source.starting_position_timestamp == null,
        source.bisect_batch_on_function_error == null,
        source.maximum_retry_attempts == null,
        source.maximum_record_age_in_seconds == null,
        source.parallelization_factor == null,
        source.tumbling_window_in_seconds == null,
        source.on_failure_destination_arn == null,
      ])
    ])
    error_message = "An SQS event_sources entry sets a stream-only setting: starting_position, starting_position_timestamp, bisect_batch_on_function_error, maximum_retry_attempts, maximum_record_age_in_seconds, parallelization_factor, tumbling_window_in_seconds or on_failure_destination_arn. An SQS mapping retries through the queue's redrive policy and parks failures in its dead letter queue instead."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      split(":", source.source_arn)[2] == "sqs" || (source.queue_visibility_timeout_seconds == null && source.minimum_visibility_multiplier == 6)
    ])
    error_message = "event_sources queue_visibility_timeout_seconds and minimum_visibility_multiplier apply to SQS sources only."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.minimum_visibility_multiplier != null && try(source.minimum_visibility_multiplier >= 1, false) &&
      (source.queue_visibility_timeout_seconds == null || try(source.queue_visibility_timeout_seconds >= 0 && source.queue_visibility_timeout_seconds <= 43200, false))
    ])
    error_message = "event_sources minimum_visibility_multiplier must be at least 1, since a visibility timeout under the function timeout redelivers every slow message, and queue_visibility_timeout_seconds must be from 0 to 43200."
  }

  validation {
    condition = var.function_timeout_seconds == null || alltrue([
      for key, source in var.event_sources :
      source.queue_visibility_timeout_seconds == null || try(source.queue_visibility_timeout_seconds >= source.minimum_visibility_multiplier * var.function_timeout_seconds, false)
    ])
    error_message = "A queue's visibility timeout must be at least minimum_visibility_multiplier times the function timeout, or a message comes back while the first attempt still runs: ${join(", ", [for key, source in var.event_sources : "${key} has ${coalesce(source.queue_visibility_timeout_seconds, 0)}s against a ${coalesce(var.function_timeout_seconds, 0)}s timeout, needs ${coalesce(source.minimum_visibility_multiplier, 6) * coalesce(var.function_timeout_seconds, 0)}s" if var.function_timeout_seconds != null && source.queue_visibility_timeout_seconds != null && try(source.queue_visibility_timeout_seconds < source.minimum_visibility_multiplier * var.function_timeout_seconds, false)])}."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.starting_position == null || contains(
        split(":", source.source_arn)[2] == "kinesis" ? ["LATEST", "TRIM_HORIZON", "AT_TIMESTAMP"] : ["LATEST", "TRIM_HORIZON"],
        coalesce(source.starting_position, "LATEST"),
      )
    ])
    error_message = "event_sources starting_position must be LATEST or TRIM_HORIZON, or AT_TIMESTAMP on a Kinesis stream."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      (source.starting_position == "AT_TIMESTAMP") == (source.starting_position_timestamp != null)
    ])
    error_message = "event_sources starting_position_timestamp is required with AT_TIMESTAMP and only with AT_TIMESTAMP."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.maximum_retry_attempts == null || (coalesce(source.maximum_retry_attempts, 0) >= -1 && coalesce(source.maximum_retry_attempts, 0) <= 10000 && floor(coalesce(source.maximum_retry_attempts, 0)) == coalesce(source.maximum_retry_attempts, 0))
    ])
    error_message = "event_sources maximum_retry_attempts must be a whole number from -1 to 10000, where -1 retries until the record expires."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.maximum_record_age_in_seconds == null || coalesce(source.maximum_record_age_in_seconds, -1) == -1 || (coalesce(source.maximum_record_age_in_seconds, 60) >= 60 && coalesce(source.maximum_record_age_in_seconds, 60) <= 604800)
    ])
    error_message = "event_sources maximum_record_age_in_seconds must be -1, which keeps records until they expire, or from 60 to 604800."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.parallelization_factor == null || (coalesce(source.parallelization_factor, 1) >= 1 && coalesce(source.parallelization_factor, 1) <= 10 && floor(coalesce(source.parallelization_factor, 1)) == coalesce(source.parallelization_factor, 1))
    ])
    error_message = "event_sources parallelization_factor must be a whole number from 1 to 10."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.tumbling_window_in_seconds == null || (coalesce(source.tumbling_window_in_seconds, 0) >= 0 && coalesce(source.tumbling_window_in_seconds, 0) <= 900 && floor(coalesce(source.tumbling_window_in_seconds, 0)) == coalesce(source.tumbling_window_in_seconds, 0))
    ])
    error_message = "event_sources tumbling_window_in_seconds must be a whole number from 0 to 900."
  }

  validation {
    condition = alltrue([
      for key, source in var.event_sources :
      source.on_failure_destination_arn == null || can(regex("^arn:aws[a-z-]*:(sqs|sns):[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_.-]+$", coalesce(source.on_failure_destination_arn, "-")))
    ])
    error_message = "event_sources on_failure_destination_arn must be an SQS queue ARN or an SNS topic ARN."
  }
}

variable "policy_name_prefix" {
  description = "Prefix of each inline policy name, which is <prefix>-<key>. Change it only when two calls of this module attach to the same role with overlapping keys."
  type        = string
  default     = "event-source"

  validation {
    condition     = can(regex("^[A-Za-z0-9_+=,.@-]{1,27}$", var.policy_name_prefix))
    error_message = "policy_name_prefix must be 1 to 27 characters of letters, digits and _+=,.@-, which leaves room for the key inside the 128 character policy name limit."
  }
}
