# terraform-aws-lambda-api

One zip-packaged API Lambda per application, run behind the AWS Lambda Web Adapter and served
through a `live` alias. The module creates the function and its log group. Each change publishes a
version, and the alias moves to it in the same apply. It also creates a pruner that keeps one
published version and a warm ping on the alias. SnapStart and a worker function are optional; the
worker is built from the same artifact with a different handler.

A FastAPI application runs unchanged. The Web Adapter layer starts the application's own web
server, then turns each API Gateway event into an HTTP request to it, so no Mangum or other handler
shim is needed.

The application owns the execution role and passes it in. This module only attaches the managed
policies it is given to that role. The artifact bucket is the environment's, made by
WebbPulse-Platform, and is not created here.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-api`.

## Usage

```hcl
module "api_lambda" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-api"
  version = "~> 2.0"

  function_name = "example-production-api"
  role_arn      = aws_iam_role.api.arn

  artifact = {
    s3_bucket         = var.artifact_s3_bucket
    s3_key            = var.artifact_s3_key
    s3_object_version = var.artifact_s3_object_version
    source_code_hash  = var.artifact_source_code_hash
  }

  policy_arns = {
    logs   = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    tables = aws_iam_policy.api_tables.arn
  }

  environment_variables = local.lambda_environment
  log_retention_days    = 30
}

module "api" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api"
  version = "~> 2.0"

  name = "example-production-api"

  integrations = {
    app = module.api_lambda.http_api_integration
  }
}
```

`http_api_integration` is `{ lambda_function_name, lambda_invoke_arn, lambda_qualifier }`. It
carries the alias's invoke ARN plus the alias name, which http-api puts on its invoke permission.

A runnable example is in [`examples/lambda-api-basic`](../../examples/lambda-api-basic/).

## The artifact

`artifact` takes the outputs of the WebbPulse-Artifacts `python-lambda-zip` reusable workflow as
they are:

| `artifact` field | Workflow output | Value |
| --- | --- | --- |
| `s3_bucket` | `s3-bucket` | The environment's `LAMBDA_ARTIFACT_BUCKET` |
| `s3_key` | `s3-key` | `lambda/<artifact-name>/<content-hash>.zip` |
| `s3_object_version` | `s3-object-version` | Version id, empty on an unversioned bucket; empty is treated as unset |
| `source_code_hash` | `source-code-hash` | Base64 SHA-256 of the stored zip, 44 characters. The hex `content-hash` is refused |

Terraform owns the code. The key is content-addressed, so a build with different contents is a
new key. One apply then updates the code, publishes a version, moves `live` to it, and prunes the
version that was live before. A configuration change, such as an environment variable, publishes
and promotes the same way. A build with the same contents keeps the same key and changes nothing.
The API function and the worker read the same artifact, so they always move to the same build
together.

## Handler contract

With the Web Adapter on, which is the default, the Lambda handler is a shell script at the root of
the zip, `run.sh` unless `handler` says otherwise. The module sets
`AWS_LAMBDA_EXEC_WRAPPER=/opt/bootstrap`, so the runtime starts the adapter, and the adapter runs
the script. The script must:

1. Be at the zip root and be executable. List it in the workflow's `source-paths` (for example
   `backend/run.sh`, which lands as `run.sh`). Commit it with the execute bit set
   (`git update-index --chmod=+x backend/run.sh`). The workflow keeps the bit, and without it the
   function fails at init with a permission error.
2. Put the package root on the import path, and `exec` a web server bound to `127.0.0.1` or
   `0.0.0.0` on `$AWS_LWA_PORT` (`web_adapter_port`, 8080 by default). Use `exec` so the server
   replaces the shell and receives the shutdown signal.
3. Answer `GET $AWS_LWA_READINESS_CHECK_PATH` (`web_adapter_readiness_check_path`, `/health` by
   default) once the server is ready. The adapter forwards no request until it does.

An app that runs today as `python -m app.domains.catalog.entrypoint` maps onto it with no code
change. `webbpulse.composition.domain_entrypoint` already serves on `AWS_LWA_PORT`, then `PORT`,
then 8080:

```sh
#!/bin/sh
set -eu
cd "$LAMBDA_TASK_ROOT"
export PYTHONPATH="$LAMBDA_TASK_ROOT:$LAMBDA_RUNTIME_DIR${PYTHONPATH:+:$PYTHONPATH}"
exec python -m app.domains.catalog.entrypoint
```

A bare FastAPI app without an entrypoint module runs uvicorn directly:

```sh
#!/bin/sh
set -eu
cd "$LAMBDA_TASK_ROOT"
export PYTHONPATH="$LAMBDA_TASK_ROOT:$LAMBDA_RUNTIME_DIR${PYTHONPATH:+:$PYTHONPATH}"
exec python -m uvicorn app.main:app --host 127.0.0.1 --port "$AWS_LWA_PORT"
```

`LAMBDA_TASK_ROOT` is where the zip is unpacked (`/var/task`). The workflow installs the
dependencies there. `LAMBDA_RUNTIME_DIR` holds the runtime's own boto3, which the workflow strips
from the zip unless the project declares it. Settings the image builds set with `ENV` go in
`environment_variables` instead, for example `DOMAIN`, `RUN_STARTUP_TASKS` and `AWS_LWA_ASYNC_INIT`.
The image's `PATH`, `VIRTUAL_ENV` and `PYTHONPATH` lines are replaced by the script above.

The workflow's own `handler` input is separate: it is the Python object the build imports as a
smoke check. Pass the app factory or app object, for example
`app.domains.catalog.entrypoint.build_app`, not `run.sh`.

A consumer that is a FastAPI app on the adapter's pass-through path (`AWS_LWA_PASS_THROUGH_PATH`)
runs as the worker with `web_adapter = true` and its own script, such as `worker.sh`. A worker with
a plain Python handler leaves `web_adapter` unset and names `module.attribute` as its handler. With
`web_adapter_layer_arn = null` the API function drops the adapter entirely and `handler` is a
Python `module.attribute`.

## Web Adapter cold start

No figure for the adapter's own share of a cold start is published, either by the project
(awslabs/aws-lambda-web-adapter) or by AWS, and this module has not measured one. What is known:

- The adapter is a native binary of about 1.5 MB (layer version 28, adapter 1.0.1, is 1,554,198
  bytes). Lambda unpacks it with the function, and it starts before the application.
- The adapter then polls the readiness path until the application answers, so init also includes
  the time uvicorn takes to bind. For these apps, the init cost is dominated by importing the
  application, which the workflow reports under `python -X importtime`.

To measure it, deploy the same build twice, once behind the adapter and once with
`web_adapter_layer_arn = null` and a Mangum handler. Compare the `Init Duration` on the `REPORT`
lines of cold invocations.

`AWS_LWA_ASYNC_INIT=true` lets an application that takes longer than Lambda's 10 second init limit
finish starting during the first invocation instead of failing init. The adapter ignores it under
SnapStart and provisioned concurrency.

## IAM

### The deploy role (`AWS_DEPLOY_ROLE_ARN`) for the artifacts workflow

The `python-lambda-zip` workflow assumes this role through GitHub OIDC. It needs exactly:

```json
[
  {
    "Sid": "UploadArtifacts",
    "Effect": "Allow",
    "Action": ["s3:PutObject", "s3:GetObject"],
    "Resource": "arn:aws:s3:::<LAMBDA_ARTIFACT_BUCKET>/lambda/<artifact-name>/*"
  },
  {
    "Sid": "SeeMissingKeysAs404",
    "Effect": "Allow",
    "Action": "s3:ListBucket",
    "Resource": "arn:aws:s3:::<LAMBDA_ARTIFACT_BUCKET>"
  },
  {
    "Sid": "MintCodeArtifactToken",
    "Effect": "Allow",
    "Action": "codeartifact:GetAuthorizationToken",
    "Resource": "arn:aws:codeartifact:us-west-2:<CODEARTIFACT_DOMAIN_OWNER>:domain/webbpulse"
  },
  {
    "Sid": "CodeArtifactBearerToken",
    "Effect": "Allow",
    "Action": "sts:GetServiceBearerToken",
    "Resource": "*",
    "Condition": { "StringEquals": { "sts:AWSServiceName": "codeartifact.amazonaws.com" } }
  },
  {
    "Sid": "ReadPackages",
    "Effect": "Allow",
    "Action": "codeartifact:ReadFromRepository",
    "Resource": "arn:aws:codeartifact:us-west-2:<CODEARTIFACT_DOMAIN_OWNER>:repository/webbpulse/shared"
  }
]
```

- `s3:GetObject` covers the workflow's `head-object`, which runs before the upload and again after
  it.
- `s3:ListBucket` has no `s3:prefix` condition on purpose. The workflow never lists. The grant is
  what makes S3 answer a `head-object` on a key that does not exist yet with 404 rather than 403,
  and the workflow treats a 403 as a failure. A `head-object` request carries no `s3:prefix`, so a
  prefix condition would turn that 404 back into a 403.
- If the bucket uses SSE-KMS with a customer managed key, also grant `kms:GenerateDataKey` and
  `kms:Decrypt` on that key. SSE-S3 needs nothing more.
- The CodeArtifact statements are only needed while `codeartifact-domain` is set, which it is by
  default.

### The Terraform apply principal

Lambda reads the zip with the credentials of whoever calls `CreateFunction` or
`UpdateFunctionCode`, not as a service. So the principal that runs the apply needs `s3:GetObject`
on `arn:aws:s3:::<LAMBDA_ARTIFACT_BUCKET>/lambda/<artifact-name>/*`. It also needs
`s3:GetObjectVersion` when `s3_object_version` is set, and `kms:Decrypt` on an SSE-KMS bucket. The
bucket must be in the function's region. The pruner, the warm ping rule and their permissions are
ordinary Lambda, IAM, EventBridge and CloudWatch Logs resources for that principal.

### A deploy outside Terraform

There should be none: Terraform owns the code, and the next apply reverts an out-of-band change. If
a pipeline must deploy directly anyway, its role needs `s3:GetObject` and `s3:GetObjectVersion` on
the key, for the reason above. It also needs `lambda:UpdateFunctionCode`, `lambda:PublishVersion`,
`lambda:GetFunction` and `lambda:GetFunctionConfiguration` on
`arn:aws:lambda:<region>:<account>:function:<function_name>`. And it needs `lambda:UpdateAlias` and
`lambda:GetAlias` on `arn:aws:lambda:<region>:<account>:function:<function_name>:live`. Repeat the
grants for the worker.

### The execution role (`role_arn`)

The module grants this role nothing on its own. Pass `AWSLambdaBasicExecutionRole` in `policy_arns`,
or grant `logs:CreateLogStream` and `logs:PutLogEvents` on `log_group_arn`, or the function writes
no logs. A VPC function also needs `AWSLambdaVPCAccessExecutionRole`. `tracing_mode = "Active"`
needs `xray:PutTraceSegments` and `xray:PutTelemetryRecords`. The functions wait on every
`policy_arns` attachment before they are created.

### GitHub Environment variables

Each app repository sets these on its `staging` and `production` Environments, never at repository
scope:

| Variable | Read by | Value |
| --- | --- | --- |
| `AWS_DEPLOY_ROLE_ARN` | the workflow's OIDC step | The environment account's deploy role, with the policy above |
| `LAMBDA_ARTIFACT_BUCKET` | the workflow's upload | The environment's artifact bucket, from WebbPulse-Platform |
| `CODEARTIFACT_DOMAIN_OWNER` | the workflow's token step | Account id owning the `webbpulse` CodeArtifact domain |

## Version pruning

Lambda keeps every published version forever, and with SnapStart on each one is a cached snapshot
billed for as long as it exists. The pruner is a small function created by this module. It lists
each function's aliases and deletes the versions nothing needs. It keeps:

- every version an alias points at or routes weight to;
- every version newer than the newest aliased one, which is a publish still in flight.

Its role may only call `lambda:DeleteFunction` on qualified ARNs (`function:<name>:*`), so a bug in
it cannot delete the function itself.

An `aws_lambda_invocation` runs the pruner again whenever an alias moves, so the apply that deploys
a build also prunes the one before it. The pruner also runs on `prune_schedule_expression` (daily by
default) to catch a version published outside Terraform. It never fails an apply. A version it
could not delete is logged in its log group as a line with `"level": "ERROR"`, and the next run
tries again.

## Warm ping

Every 5 minutes, an EventBridge rule invokes the alias, not the unqualified function. It sends an
HTTP API 2.0 `GET` request for `warm_ping_path` (`/health` by default), which the Web Adapter
forwards to the application like any other request. The request never passes through API Gateway.
So the path is not exposed by it, and the call is not in the access log or the API's metrics; it
does count in the function's own invocations. Set `warm_ping_payload` to send a different event
entirely, or `warm_ping = false` to turn it off.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `function_name` | API function name as-is; also names the log group, the warm ping rule and the pruner | required |
| `role_arn` | Execution role ARN, owned by the application | required |
| `artifact` | `{ s3_bucket, s3_key, s3_object_version, source_code_hash }` from the artifacts workflow | required |
| `handler` | Startup script at the zip root; a Python `module.attribute` when the adapter is off | `"run.sh"` |
| `web_adapter_layer_arn` | Web Adapter layer; null turns the adapter off | `arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28` (1.0.1, as in the python-lambda-base image) |
| `web_adapter_port` | `AWS_LWA_PORT`, the port the app binds | `8080` |
| `web_adapter_readiness_check_path` | `AWS_LWA_READINESS_CHECK_PATH`, polled until the app answers | `"/health"` |
| `policy_arns` | Managed policy ARNs attached to `role_arn`, keyed by a stable name | `{}` |
| `runtime` | Managed runtime; SnapStart needs `python3.12` or later | `"python3.13"` |
| `architectures` | Exactly one of `["arm64"]` or `["x86_64"]`; x86_64 also needs the `LambdaAdapterLayerX86` layer | `["arm64"]` |
| `memory_size` | API function memory in MB, 128 to 10240 | `1024` |
| `timeout` | API function timeout in seconds; 29 is the HTTP API ceiling | `29` |
| `description` | API function description | `null` |
| `environment_variables` | API function environment, merged over the adapter's, and the base of the worker's | `{}` |
| `layers` | Further layer ARNs after the adapter's; at most 4 with the adapter on, 5 without | `[]` |
| `reserved_concurrent_executions` | API function reserved concurrency; null or `-1` for none | `null` |
| `tracing_mode` | `Active`, `PassThrough`, or null to omit the block, on both functions | `null` |
| `log_retention_days` | Retention of every log group the module creates | `14` |
| `log_format` | `JSON` or `Text` | `"JSON"` |
| `application_log_level` | Minimum application log level, `JSON` only | `null` |
| `system_log_level` | Minimum platform log level, `JSON` only | `null` |
| `vpc_config` | `{ subnet_ids, security_group_ids }` for both functions; null keeps them outside a VPC | `null` |
| `alias_name` | Alias every published version is promoted to | `"live"` |
| `snapstart` | SnapStart on the API function's published versions | `false` |
| `warm_ping` | Invoke the alias on a schedule with a synthetic request | `true` |
| `warm_ping_schedule_expression` | Warm ping schedule | `"rate(5 minutes)"` |
| `warm_ping_path` | Path of the synthetic `GET` | `"/health"` |
| `warm_ping_payload` | Whole JSON event to send instead of the generated request | `null` |
| `prune_versions` | Create the version pruner | `true` |
| `prune_schedule_expression` | Backstop schedule of the pruner | `"rate(1 day)"` |
| `pruner_function_name` | Pruner function and role name; null for `<function_name>-prune` | `null` |
| `worker` | Optional second function from the same artifact; see the shape below | `null` |
| `tags` | Extra tags on every resource the module creates | `{}` |

```hcl
worker = object({
  function_name                  = string
  handler                        = string                    # worker.sh, or module.attribute
  web_adapter                    = optional(bool, false)     # true for a FastAPI consumer on the adapter
  memory_size                    = optional(number, 1024)
  timeout                        = optional(number, 60)
  environment_variables          = optional(map(string), {}) # merged over environment_variables
  role_arn                       = optional(string)          # role_arn when unset
  reserved_concurrent_executions = optional(number)
  snapstart                      = optional(bool, false)
  description                    = optional(string)
})
```

## Outputs

| Name | Description |
| --- | --- |
| `function_name` | API function name |
| `function_arn` | API function ARN, unqualified |
| `version` | Version the alias points at |
| `alias_name` | Alias name; http-api's `lambda_qualifier` |
| `alias_arn` | Alias ARN |
| `alias_invoke_arn` | Alias invoke ARN; http-api's `lambda_invoke_arn` |
| `http_api_integration` | `{ lambda_function_name, lambda_invoke_arn, lambda_qualifier }` for an http-api `integrations` entry |
| `log_group_name` | API function log group name |
| `log_group_arn` | API function log group ARN |
| `role_name` | Role name derived from `role_arn`, which `policy_arns` were attached to |
| `worker_function_name` | Worker function name, null without a worker |
| `worker_function_arn` | Worker function ARN, unqualified, null without a worker |
| `worker_version` | Version the worker's alias points at, null without a worker |
| `worker_alias_arn` | Worker alias ARN, for event source mappings and schedules, null without a worker |
| `worker_alias_invoke_arn` | Worker alias invoke ARN, null without a worker |
| `worker_log_group_name` | Worker log group name, null without a worker |
| `worker_log_group_arn` | Worker log group ARN, null without a worker |
| `warm_ping_rule_arn` | Warm ping rule ARN, null when `warm_ping` is off |
| `warm_ping_input` | The event the warm ping sends, null when `warm_ping` is off |
| `pruner_function_name` | Pruner function name, null when `prune_versions` is off |
| `pruner_log_group_name` | Pruner log group name, null when `prune_versions` is off |

## Gotchas

- The pinned adapter layer is in us-west-2 and for arm64. A function in another region or on
  x86_64 needs that region's `LambdaAdapterLayerArm64` or `LambdaAdapterLayerX86` ARN in
  `web_adapter_layer_arn`. Otherwise the apply fails, because Lambda refuses a layer from another
  region.
- Nothing is under `ignore_changes`. A pipeline that calls `UpdateFunctionCode` or `UpdateAlias`
  outside Terraform is undone by the next apply; deploy by passing the new key in `artifact`.
- Wire everything that invokes the functions to the alias, not the unqualified ARN. An invoke of the
  unqualified function runs `$LATEST`, which skips SnapStart, and a permission on one does not cover
  the other. http-api needs `lambda_qualifier`, which `http_api_integration` carries.
- Moving an existing function onto this module turns `publish` on. The first apply publishes
  version 1 and creates the alias. Switch http-api to `http_api_integration` in the same apply so
  the integration and its permission move to the alias together. The permission is replaced, so
  for a moment there is no permission at all.
- SnapStart with the Web Adapter has not been tried with these apps. The snapshot would be taken
  with uvicorn already listening. Leave `snapstart` off until a staging function proves it. With it
  on, each publish waits while Lambda initialises the code and takes the snapshot, so the apply
  takes minutes longer. Code that fails at init then fails the publish rather than the first
  request.
- The pruner keeps any version newer than the alias's, so a publish that failed before the alias
  moved leaves one extra version until the next successful deploy.
- `pruner_function_name` is required when `function_name` is longer than 58 characters. The default
  `<function_name>-prune` would pass Lambda's and IAM's 64 character limit.
- The readiness and warm ping paths must answer without a dependency call and without
  authentication. No authorizer runs on a direct invoke, and a readiness check that waits on a
  database holds up every cold start.
