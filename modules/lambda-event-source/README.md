# terraform-aws-lambda-event-source

Lambda event source mappings from SQS queues, DynamoDB streams and Kinesis streams to one function or
alias, with a least privilege inline policy per mapping on the target's role: read on the source,
`kms:Decrypt` on its key when one is given, and `sqs:SendMessage` or `sns:Publish` on the on failure
destination when one is set. One call takes a map, so a worker's every source is wired in one block.

It exists for functions this repository does not create from `lambda-function`, above all the
worker the `lambda-api` module puts behind an alias: point `function_name` at `worker_alias_arn` and
`role_name` at the worker's role, and every mapping follows the alias across deploys instead of
invoking `$LATEST`. A function built with `lambda-function` keeps using that module's own
`sqs_event_sources` and `dynamodb_stream_event_sources`.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-event-source`.

## Usage

```hcl
module "worker_event_sources" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-event-source"
  version = "~> 2.46"

  function_name = module.api_lambda.worker_alias_arn
  role_name     = "${local.prefix}-worker"

  event_sources = {
    jobs = {
      source_arn          = module.jobs_queue.queue_arn
      maximum_concurrency = 5
    }
    users = {
      source_arn                 = module.tables.stream_arns["users"]
      filter_patterns            = [jsonencode({ eventName = ["REMOVE"] })]
      on_failure_destination_arn = module.users_failures.queue_arn
    }
  }
}
```

## One alias per source

A worker that dispatches by alias, one alias per source, is still one call. Give the worker's
unqualified ARN as `function_name` and each entry its own `function_qualifier`; an entry may instead
set its own `function_name`, such as a full alias ARN. Either field left null falls back to the
call's value, so an entry with neither invokes exactly what it did before these fields existed.

```hcl
module "worker_event_sources" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-event-source"
  version = "~> 2.61"

  function_name            = module.api_lambda.workers["worker"].function_arn
  role_name                = module.api_lambda.worker_role_name
  function_timeout_seconds = local.worker_timeout

  event_sources = {
    for alias, queue in module.queues : alias => {
      source_arn                       = queue.queue_arn
      function_qualifier               = alias
      queue_visibility_timeout_seconds = queue.visibility_timeout_seconds
    }
  }
}
```

Every mapping still grants `role_name` and is checked against `function_timeout_seconds`, so every
target has to be that one function or one of its aliases. The plan fails on an empty per-source
`function_name`, a malformed `function_qualifier`, and a qualifier, the entry's own or the call's,
on a `function_name` that is already a qualified ARN.

Collapsing a `for_each` of single-source calls into one call keeps every mapping and policy, because
the inner keys do not change. Move each resource across module instances, two `moved` blocks per
source:

```hcl
moved {
  from = module.worker_event_source["jobs"].aws_lambda_event_source_mapping.this["jobs"]
  to   = module.worker_event_source[0].aws_lambda_event_source_mapping.this["jobs"]
}

moved {
  from = module.worker_event_source["jobs"].aws_iam_role_policy.this["jobs"]
  to   = module.worker_event_source[0].aws_iam_role_policy.this["jobs"]
}
```

## Capping concurrency

On an SQS source, `maximum_concurrency` is the recommended cap. It sets the mapping's
`scaling_config`, which limits how many concurrent invocations that one queue's poller drives. The
poller stops pulling instead of the function throttling, so a message waits in the queue rather than
failing into a throttle, coming back, and spending a receive count on the way to the dead letter
queue, which is what reserved concurrency on the function does to an SQS consumer. It is per
mapping, so two queues on one worker are capped independently.

`maximum_concurrency` does not exist on a stream mapping, and the module rejects it there. A stream
consumer runs one batch per shard times `parallelization_factor`, so it is capped by choosing
`parallelization_factor` deliberately (1, the default, unless the stream falls behind) together with
the worker's reserved concurrency, which the `lambda-api` module takes as an opt-in input.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `function_name` | Function name, unqualified ARN or alias ARN every mapping invokes. Prefer an alias. | required |
| `function_qualifier` | Alias or version appended as `name:qualifier`. Not with an already qualified ARN. | `null` |
| `role_name` | The target's execution role name, which gets one inline policy per mapping. Required when `attach_role_policies` is true. | `null` |
| `attach_role_policies` | Set false to attach nothing and use the `policy_json` output instead. Known at plan time, so an unknown `role_name` never makes the count unknown. | `true` |
| `policy_name_prefix` | Inline policies are named `<prefix>-<key>`. | `"event-source"` |
| `function_timeout_seconds` | The target's timeout, such as the `lambda-api` worker's `timeout`. Set, it checks each SQS mapping's `queue_visibility_timeout_seconds`. | `null` |
| `event_sources` | Map of a stable key to one source, fields below. Must not be empty. | required |

`event_sources` fields:

| Field | Applies to | Description | Default |
| --- | --- | --- | --- |
| `source_arn` | all | SQS queue ARN, DynamoDB stream ARN or Kinesis stream ARN. The type follows from it. | required |
| `function_name` | all | The function this mapping invokes, overriding the call's `function_name`. | the call's |
| `function_qualifier` | all | Alias or version appended as `name:qualifier`, overriding the call's `function_qualifier`. | the call's |
| `enabled` | all | Whether the mapping polls. | `true` |
| `batch_size` | all | Records per invocation, 1 to 10000. | `10` for SQS, `100` for streams |
| `maximum_batching_window_in_seconds` | all | Wait to fill a batch, 0 to 300. Required at 1 or more for an SQS `batch_size` above 10. | service default, 0 |
| `function_response_types` | all | `["ReportBatchItemFailures"]` or `[]`. | `["ReportBatchItemFailures"]` |
| `filter_patterns` | all | Filter patterns as JSON strings, from `jsonencode()`. | `[]` |
| `kms_key_arn` | all | The source's customer managed key, granted `kms:Decrypt`. | `null` |
| `maximum_concurrency` | SQS | `scaling_config` cap, 2 to 1000. The recommended cap on an SQS consumer. | `null` |
| `queue_visibility_timeout_seconds` | SQS | The queue's visibility timeout, 0 to 43200. With `function_timeout_seconds` set, the plan fails unless it is at least `minimum_visibility_multiplier` times that timeout. | `null` |
| `minimum_visibility_multiplier` | SQS | The multiple of the function timeout this queue's visibility timeout must reach, at least 1. Lower it for one queue whose messages finish well inside the timeout; the other mappings keep 6. | `6` |
| `starting_position` | streams | `LATEST`, `TRIM_HORIZON`, or on Kinesis `AT_TIMESTAMP`. | `"LATEST"` |
| `starting_position_timestamp` | Kinesis | RFC 3339 timestamp, with `AT_TIMESTAMP` only. | `null` |
| `bisect_batch_on_function_error` | streams | Split a failing batch to isolate the bad record. | `true` |
| `maximum_retry_attempts` | streams | -1 to 10000. | `10` |
| `maximum_record_age_in_seconds` | streams | -1, or 60 to 604800. | service default, -1 |
| `parallelization_factor` | streams | Concurrent batches per shard, 1 to 10. | service default, 1 |
| `tumbling_window_in_seconds` | streams | 0 to 900. | off |
| `on_failure_destination_arn` | streams | SQS queue or SNS topic for discarded batches. | `null` |

## Outputs

| Name | Description |
| --- | --- |
| `function_target` | The call-level target string. |
| `function_targets` | Key to the target string each mapping was given, per-source overrides applied. |
| `event_source_mapping_uuids` | Key to mapping UUID, the handle for pausing a source without destroying it. |
| `event_source_mapping_arns` | Key to mapping ARN. |
| `event_source_mapping_function_arns` | Key to the function or alias ARN Lambda resolved. |
| `source_types` | Key to `sqs`, `dynamodb` or `kinesis`. |
| `policy_json` | Key to the inline policy document, attached unless `attach_role_policies` is false. |

## Gotchas

- Each mapping `depends_on` the inline policies. `CreateEventSourceMapping` checks the target's role
  can read the source during the create call, so without that edge a fresh apply races the grant and
  fails with a permissions error that looks like a misconfigured role. With
  `attach_role_policies = false` that ordering is the consumer's job.
- The map key names both the mapping and its policy in state. Renaming a key destroys the mapping
  and creates a new one; on a stream that is a new iterator from `starting_position`.
- Changing `function_name` from the unqualified function to an alias is an in-place update of the
  mapping, not a replacement, so a stream keeps its position.
- Stream-only settings on an SQS source, and `maximum_concurrency` on a stream, are rejected at
  plan rather than silently dropped. An SQS mapping has no on failure destination: failures go to
  the queue's own dead letter queue through its redrive policy.
- `ListStreams` is granted on the stream ARN, matching the `identity` and `lambda-function` grants.
  Lambda's poller works with that scope.
- An on failure destination encrypted with a customer managed key also needs `kms:GenerateDataKey`
  and `kms:Decrypt` on that key for the role. The module does not know the destination's key, so add
  that grant alongside.
- The function must be in the same region as the sources. A mapping is regional.
