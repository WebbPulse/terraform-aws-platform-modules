# terraform-aws-lambda-api

One zip-packaged API Lambda per application, run behind the AWS Lambda Web Adapter and served
through a `live` alias, plus any number of worker functions built from the same zip. The module
creates the functions, their execution roles and log groups, the aliases, a version pruner and a
warm ping on the API alias. SnapStart and a VPC are optional.

A FastAPI application runs unchanged. The Web Adapter layer starts the application's own web
server, then turns each API Gateway event into an HTTP request to it, so no Mangum or other handler
shim is needed.

By default the application's deploy workflow ships code, not Terraform: Terraform creates the
functions once from a small placeholder zip the module builds itself, then leaves the code and the
aliases alone, so the module and the product's zip CI can land in one PR. The artifact
bucket is the environment's, made by WebbPulse-Platform, and is not created here.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-api`.

## Usage

```hcl
module "api_lambda" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/lambda-api"
  version = "~> 2.46"

  name = "example-production"

  artifact = {
    s3_bucket = var.artifact_s3_bucket
    s3_key    = "lambda/example-production-api/bootstrap.zip"
  }

  api_role = {
    additional_policy_arns = { tables = aws_iam_policy.api_tables.arn }
    secret_arns            = [aws_secretsmanager_secret.app.arn]
  }

  environment_variables = local.lambda_environment

  lambda_permission_statement_id = "AllowHttpApiInvokeLive"

  workers = {
    export = {
      handler                = "app.export.handler"
      timeout                = 900
      ephemeral_storage_size = 2048
    }
  }
}

module "api" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api"
  version = "~> 2.46"

  name = "example-production-api"

  integrations = {
    app = module.api_lambda.http_api_integration
  }
}
```

`http_api_integration` is `{ lambda_function_name, lambda_invoke_arn, lambda_qualifier,
lambda_permission_statement_id }`. It carries the alias's invoke ARN and name, which http-api puts
on its invoke permission.

A runnable example, with an SQS consumer wired to a worker alias, is in
[`examples/lambda-api-basic`](../../examples/lambda-api-basic/).

## Code delivery

### `code_delivery = "ci"`, the default

Terraform creates each function from its bootstrap package (see
[The bootstrap package](#the-bootstrap-package)) without publishing, and points every alias at
`$LATEST`. From then on it ignores the function's `s3_bucket`, `s3_key`, `s3_object_version`,
`filename` and `source_code_hash`, and each alias's `function_version`. An alias added later, such as
a new `extra_aliases` entry, starts on the function's latest published version, read after the
function is applied, so a deploy publishing during the apply cannot fail it. Changing the bootstrap
`artifact` or `bootstrap_package` after the first apply is therefore ignored: it plans no change and
replaces nothing.

The application's deploy workflow is the only publisher, unless `publish_settings_changes` is on. After the build uploads the zip, it
publishes each function, which takes the new code and the function's current configuration into one
version, and then moves that function's aliases. The `deploy_targets` output says what to move: a
map of function name to alias names, `live` first and then any `extra_aliases`.

```yaml
- name: Publish and move aliases
  env:
    BUCKET: ${{ needs.build.outputs.s3-bucket }}
    KEY: ${{ needs.build.outputs.s3-key }}
    OBJECT_VERSION: ${{ needs.build.outputs.s3-object-version }}
    TARGETS: ${{ vars.LAMBDA_DEPLOY_TARGETS }}
  run: |
    set -euo pipefail
    version_args=()
    if [ -n "$OBJECT_VERSION" ]; then version_args=(--s3-object-version "$OBJECT_VERSION"); fi
    jq -r 'to_entries[] | "\(.key) \(.value | join(" "))"' <<<"$TARGETS" |
    while read -r fn aliases; do
      version=$(aws lambda update-function-code --function-name "$fn" \
        --s3-bucket "$BUCKET" --s3-key "$KEY" "${version_args[@]}" \
        --publish --query Version --output text)
      aws lambda wait published-version-active --function-name "$fn" --qualifier "$version"
      for alias in $aliases; do
        aws lambda update-alias --function-name "$fn" --name "$alias" \
          --function-version "$version" >/dev/null
      done
      echo "$fn -> $version ($aliases)"
    done
```

`LAMBDA_DEPLOY_TARGETS` is `jsonencode(module.api_lambda.deploy_targets)`, set on the GitHub
Environment. Function names only change when the plane changes them, so the variable is stable. The
role the step runs as needs `deploy_policy_json` (see IAM). Rolling back is the last loop with an
older version number.

A plane apply that changes configuration (environment, layers, memory, timeout, VPC) lands on
`$LATEST` only. The aliases keep serving the old version until the next deploy. After such an apply,
unless `publish_settings_changes` is on, re-run the app's deploy workflow (`workflow_dispatch`) to publish the new configuration with the
current code. Until the first deploy, every alias serves `$LATEST`, the bootstrap package.

### Live alias drift check

That gap is easy to miss, because the apply succeeds and nothing is wrong with `$LATEST`. So every
plan under `ci` delivery reads the API alias's live version (`check_live_alias`, on by default) and
compares its memory, timeout, runtime, handler, architectures, layers, ephemeral storage and
environment with this configuration. When they differ, the plan and apply carry a warning that
names the version and the fields:

```
example-production-api:live serves version 41, whose environment, memory_size differ from this
configuration. ...
```

The warning shows on the plan that makes the change, since the live version has not moved yet, and
on every plan after it until a deploy publishes. It is a check block, so it never fails a plan or an
apply. A failed read, such as before the function exists, is a warning too. An alias still on
`$LATEST` before the first deploy passes. Workers and VPC settings are not compared; they change
alongside the API in practice, and the warning on the API is the prompt to redeploy them all.

The check needs `lambda:GetFunction` on the alias, which the plan roles' `ReadOnlyAccess` grants.
A root's own `terraform test` that loads this module must either override
`data.aws_lambda_function.api_live` (with `version = "$LATEST"`, for example) or set
`check_live_alias = false`, because a mocked or unreachable read fails the run there.

Set `publish_settings_changes = true` to close the gap in the apply itself.

### Publishing settings changes

With `publish_settings_changes = true`, an apply that changes a function's versioned settings
(environment, memory, timeout, layers, handler, runtime, role, tracing, logging, ephemeral storage,
SnapStart or VPC) also makes them live, with no deploy run. It is off by default and needs `ci`
delivery. The module adds a small function, `<name>-settings`, and one `aws_lambda_invocation` per
function whose trigger is a hash of those settings. For each function whose hash changed, it:

1. compares the code of `$LATEST` with the code each alias serves, and goes on only when they match;
2. publishes a version, pinned to the code hash and revision it read, and waits for it to be active;
3. for the API, sends the new version the warm ping event and requires an answer below 400. Workers
   are not invoked, because that would run their job;
4. moves the lagging aliases, each pinned to the revision it read.

A deploy that has updated the code but not yet moved the alias, or an alias splitting traffic for a
canary, is waited out for up to five minutes. After that, or when the new version is unhealthy, the
apply fails, the aliases stay where they were and the next apply tries again. So code left in
`$LATEST` by a rollback is never promoted, but a settings change fails to apply until a deploy or
rollback puts the same code on both. Before the first deploy it does nothing.

- **Order removals.** The code already live gets the new settings, possibly minutes before a release's
  new code does. Remove or rename a variable only after the code that reads it is gone.
- **Turning it on** invokes the publisher once per function, so an alias that already lags is brought
  up to date by that apply.
- **Canaries.** A settings change moves the alias at once, not through CodeDeploy.
- **Deploys.** A deploy that publishes before a concurrent apply lands is corrected if the apply sees
  it. Have the deploy wait for the apply, or keep the e2e live alias check, to cover the rest.
- The log line and any error name the settings that changed, never their values.

### Canary deployments

`canary_enabled = true` lets the deploy job shift the API alias to a new version gradually through
a weighted alias, and rolls it back automatically when an alarm fires. It needs `ci` delivery and is
off by default, which creates nothing. Turning it on creates:

- a CodeDeploy Lambda application named after the API function, with a deployment group named after
  the alias, watching the alarms below and rolling back on `DEPLOYMENT_STOP_ON_ALARM` and
  `DEPLOYMENT_FAILURE`;
- a deployment config from `canary_steps`: `canary` sends `percentage` of traffic to the new version
  for `interval_minutes` and then the rest, `linear` adds `percentage` every `interval_minutes`. The
  default is 10% for 5 minutes;
- the `<name>-canary` service role CodeDeploy assumes, allowed to read alarms and to get and update
  the API alias only;
- two alarms on the alias's own metrics (`FunctionName` and `Resource = <function>:<alias>`):
  `<function>-<alias>-canary-errors`, Lambda `Errors` over `Invocations` above
  `canary_alarm_thresholds.error_rate_percent` (5%), and `<function>-<alias>-canary-p99`, p99
  `Duration` above `p99_duration_ms` (10 s; `p99_alarm = false` drops it). Missing data is not
  breaching, and neither alarm has actions: CodeDeploy polls them.

Rollback is driven by the alarms, not by a timer. CodeDeploy checks them throughout the shift and
moves all traffic back to the old version as soon as one is in alarm; the interval only sets how
long each step holds before more traffic moves. A Web Adapter app's 5xx responses are successful
invocations, not Lambda errors, so pass the HTTP API's 5xx alarm (from `api-alarms`) in
`canary_alarm_names`, up to 8 extra alarms.

CodeDeploy costs nothing for Lambda. The alarms cost about $0.30 a month for the three metrics they
read.

The deploy job starts the deployment instead of calling `update-alias` on the API alias, with an
AppSpec naming the alias, the current version and the new one, from the `canary` output:

```bash
current=$(aws lambda get-alias --function-name "$fn" --name "$alias" --query FunctionVersion --output text)
appspec=$(printf '{"version":0.0,"Resources":[{"api":{"Type":"AWS::Lambda::Function","Properties":{"Name":"%s","Alias":"%s","CurrentVersion":"%s","TargetVersion":"%s"}}}]}' \
  "$fn" "$alias" "$current" "$version")
id=$(aws deploy create-deployment --application-name "$application" \
  --deployment-group-name "$group" \
  --revision "$(jq -cn --arg c "$appspec" '{revisionType: "AppSpecContent", appSpecContent: {content: $c}}')" \
  --query deploymentId --output text)
aws deploy wait deployment-successful --deployment-id "$id"
```

`deploy_policy_json` gains `RunCanaryDeployments` for exactly that. The shared `lambda-api-deploy`
workflow does not do this yet and still moves the alias with `update-alias`, so a canary only runs
once it does. While a deployment runs the alias carries a weight for the new version; the `ci` alias
ignores `routing_config`, so a plan in the middle of a shift leaves it alone, and the pruner keeps
any weighted version.

### `code_delivery = "terraform"`

`artifact` is the code of record. A new key, version or hash updates the code. Each change, to code
or configuration, publishes a version, and every alias moves to it in the same apply. The pruner is
also invoked after any alias moves. No deploy job is involved.

### Switching

The two modes use different resource addresses: `aws_lambda_function.ci_managed` and
`aws_lambda_alias.ci_managed`, or the same names with `terraform_managed`. Move the state rather
than let Terraform replace the functions:

```sh
terraform state mv 'module.api_lambda.aws_lambda_function.ci_managed["api"]' \
  'module.api_lambda.aws_lambda_function.terraform_managed["api"]'
terraform state mv 'module.api_lambda.aws_lambda_alias.ci_managed["api/live"]' \
  'module.api_lambda.aws_lambda_alias.terraform_managed["api/live"]'
```

Repeat for each worker key and each `<key>/<alias>`.

## The artifact

`artifact` takes the outputs of the WebbPulse-Artifacts `python-lambda-zip` reusable workflow as
they are:

| `artifact` field | Workflow output | Value |
| --- | --- | --- |
| `s3_bucket` | `s3-bucket` | The environment's `LAMBDA_ARTIFACT_BUCKET` |
| `s3_key` | `s3-key` | `lambda/<artifact-name>/<content-hash>.zip` |
| `s3_object_version` | `s3-object-version` | Version id, empty on an unversioned bucket; empty is treated as unset |
| `source_code_hash` | `source-code-hash` | Base64 SHA-256 of the stored zip, 44 characters. The hex `content-hash` is refused |

With `ci` delivery the object is read only when `bootstrap_package = "artifact"`, once. Either way
its key's directory, `lambda/<artifact-name>`,
is the prefix `deploy_policy_json` lets the deploy job read; set `deploy_artifact_s3_prefix` to
widen it. Every function reads the same zip, so the API and the workers always run one build.

### The bootstrap package

With `ci` delivery the functions need code to exist before the deploy job can ship any, and that job
runs only after they exist. `bootstrap_package` says where the first code comes from.

`placeholder`, the default, needs nothing in S3. The module zips the package in
`modules/lambda-placeholder-package`, shared with `lambda-function`, on the Terraform runner and sends it with the `CreateFunction` call, so the module and the product's zip
CI can merge in one PR and apply in each environment without waiting on a first build, and the run
role needs no write on the artifact bucket. `artifact.s3_key` can name an object that does not exist
yet: only its directory is used, as the deploy job's read prefix. The package is a `run.sh` that
starts a small Python server behind the Web Adapter:

- The adapter's readiness probe gets a 200, so init completes.
- Every invocation the adapter forwards gets a 503 with `Retry-After: 60` and a JSON message naming
  the placeholder. A smoke test of `/health` fails, so a placeholder-only alias never counts as
  deployed.
- An event on the pass-through path (`AWS_LWA_PASS_THROUGH_PATH`, `/events` by default) has its
  connection dropped, so the invocation fails and the queue or stream retries it rather than losing
  it.
- A function whose handler is not `run.sh`, such as a Python-handler worker or a Web Adapter worker
  with its own script, fails init or import until the deploy. That also fails each invocation, so
  its event source retries it.

`artifact` creates every function from the object at `artifact.s3_bucket`/`artifact.s3_key`, which
must already exist when the first apply runs: `CreateFunction` reads it during the call. Use it for
a product that wants its real code serving from the first apply. Seed it by having the build's
publish step copy the zip it built to `lambda/<artifact-name>/bootstrap.zip` whenever that key is
missing. The shared Artifacts `python-lambda-zip.yml` workflow does this when you set its
`seed-bootstrap-key` input to `artifact.s3_key`: it copies the uploaded zip there only when the key
is missing, never overwrites it, and reports `bootstrap-seeded`. See
[Seeding the bootstrap object](https://github.com/WebbPulse/WebbPulse-Artifacts/blob/84fd30388f224ceecf8317646ce03856b98f29c2/README.md#seeding-the-bootstrap-object).

Both are read once. Switching `bootstrap_package` on an existing function plans no change, and the
first deploy replaces either package. `terraform` delivery ignores `bootstrap_package` and always
reads `artifact`.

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
runs as a worker with `web_adapter = true` and its own script, such as `worker.sh`. A worker with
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

## Workers

`workers` is a map of further functions keyed by a short name. Each one runs the shared zip with its
own `handler`, `timeout` (up to 900 s), `memory_size`, `ephemeral_storage_size` and
`environment_variables`, which merge over the top-level ones unless `inherit_api_environment` is false, which gives the worker only its own plus the Web Adapter variables when `web_adapter` is true, for a worker that would otherwise cross the 4 KB limit. Each gets the `live` alias, plus one
alias per entry in `extra_aliases`. Every alias is kept on the same version as `live`: by the deploy
step under `ci` delivery, and by Terraform under `terraform`. Each worker is pruned like the API
function. A worker runs as the shared `<name>-worker` role unless it sets `role`.

The application owns the triggers. Point an event source mapping at the `workers` output's
`alias_arn`, or at a value in its `extra_alias_arns` when a stream consumer needs its own qualifier.
Do not point it at the unqualified function. Grant the event source's read actions to the worker's
`role_name` in the same output.

### A role of its own

Set `role` on a worker whose grants must stay separate from the other workers'. It takes the same
fields as `worker_role` and inherits none of them; `role = {}` gives only the logs, tracing
and VPC grants. The name defaults to `<name>-worker-<key>`.

```hcl
workers = {
  events = { handler = "app.worker.handler" }

  integrations = {
    handler     = "integrations.sh"
    web_adapter = true
    role = {
      secret_arns     = [aws_secretsmanager_secret.integrations.arn]
      dynamodb_access = { read_write = [local.integrations_table_arn], read_only = [local.users_table_arn] }
    }
  }
}
```

An HTTP worker goes straight into http-api:

```hcl
integrations = {
  backend      = module.api_lambda.http_api_integration
  integrations = module.api_lambda.workers["integrations"].http_api_integration
}
```

A policy that names one of this module's own outputs, such as an invoke grant on another worker's
`extra_alias_arns`, cannot be passed back in through `role`: that is a cycle. Build the ARN from the
function name, or attach an `aws_iam_role_policy` to `workers["<key>"].role_name`.

Moving an existing worker onto its own role under `ci` delivery changes `$LATEST` only. The live
version keeps running as the shared role until the next deploy, or until the settings publisher runs
in the same apply. So add `role` first, and remove the grants from `worker_role` only after that
version is live. The shared role stays, with log write on every worker's log group, even when every
worker has its own.

Concurrency:

- An SQS consumer is capped on its mapping with `scaling_config { maximum_concurrency }`. This
  module does not reserve concurrency for it.
- `maximum_concurrency` is SQS-only. A Kinesis or DynamoDB stream consumer that must be capped sets
  `reserved_concurrent_executions` on its worker entry. That is opt-in and unset by default.
  Reserved concurrency is taken out of the account's pool even when idle.

Check queue visibility timeouts in `lambda-event-source` instead: pass the worker's `timeout` as
`function_timeout_seconds` and each queue's visibility timeout as that mapping's
`queue_visibility_timeout_seconds`. The plan then fails unless every queue's timeout is at least six
times the worker's, the AWS guidance for SQS event sources, and one mapping can lower its own
`minimum_visibility_multiplier` (never under 1) without relaxing the others. A shorter timeout
returns a message to the queue while its first attempt is still running. The per-worker
`sqs_visibility_timeout_seconds` is superseded by that check, since it holds one value for a worker
that several queues may feed; it still fails the plan under six times `timeout` when set.

## IAM

### Execution roles

The module creates roles that trust `lambda.amazonaws.com`. One is `<name>-api` (`api_role.name`
overrides it) for the API function. It may carry several domains' permissions at once. The other is
`<name>-worker` (`worker_role.name`), shared by every worker without a `role` and created only when
`workers` is not empty. Each worker with a `role` adds `<name>-worker-<key>` (`role.name`). Below,
`<role>` is `api_role`, `worker_role` or a worker's `role`.

Each role gets one inline policy, `lambda-api-runtime`, with exactly:

| Statement | Actions | Resource | When |
| --- | --- | --- | --- |
| `WriteOwnLogs` | `logs:CreateLogStream`, `logs:PutLogEvents` | the log groups of the role's functions, `:*`; the shared worker role covers every worker's | always |
| `WriteTraces` | `xray:PutTraceSegments`, `xray:PutTelemetryRecords`, `xray:GetSamplingRules`, `xray:GetSamplingTargets` | `*` | `tracing_mode` set |
| `ManageVpcNetworkInterfaces` | `ec2:CreateNetworkInterface`, `ec2:DescribeNetworkInterfaces`, `ec2:DescribeSubnets`, `ec2:DeleteNetworkInterface`, `ec2:AssignPrivateIpAddresses`, `ec2:UnassignPrivateIpAddresses` | `*` | `vpc_config` set |
| `ReadSecrets` | `secretsmanager:GetSecretValue` | `<role>.secret_arns` | list not empty |
| `DecryptWithKeys` | `kms:Decrypt` | `<role>.kms_key_arns` | list not empty |

Set `<role>.kms_via_services` to service prefixes such as `["secretsmanager", "dynamodb"]` to put a
`kms:ViaService` condition on `DecryptWithKeys`, one `<service>.<region>.amazonaws.com` per entry in
the current region, so the keys decrypt only through those services. Null, the default, leaves the
grant unconditioned.

Anything else the application needs goes on the role:

- `additional_policy_arns`: customer or AWS managed policies, keyed by a stable name. Use these
  once the application's grants approach the 10,240-character limit on a role's inline policies.
- `inline_policies`: JSON documents keyed by policy name.
- `dynamodb_access`: table ARNs in three tiers, rendered into a customer-managed policy
  `<role name>-dynamodb-access` attached to the role. A managed policy keeps a monolith role's table
  grants out of the 10,240-character inline budget; the plan fails if the document passes the 6,144
  characters IAM allows a managed policy. It counts toward IAM's default of 10 managed policies per
  role alongside `additional_policy_arns`.

| Tier | Statement | Actions | Resource |
| --- | --- | --- | --- |
| `read_write` | `ReadWriteOwnTables` | `BatchGetItem`, `BatchWriteItem`, `ConditionCheckItem`, `DeleteItem`, `DescribeTable`, `GetItem`, `PutItem`, `Query`, `Scan`, `TransactGetItems`, `TransactWriteItems`, `UpdateItem` | each table and `<table>/index/*` |
| `read_only` | `ReadSharedTables` | `BatchGetItem`, `DescribeTable`, `GetItem`, `Query`, `Scan` | each table and `<table>/index/*` |
| `streams` | `ReadTableStreams`, `ListStreams` | `DescribeStream`, `GetRecords`, `GetShardIterator`; `ListStreams` on `*` | `<table>/stream/*` |

The API role serves every domain at once, so pass the union of the domains' tables. A table one
domain writes and another reads is granted `read_write` only, and duplicates collapse, so
`flatten([for d in local.domains : d.tables])` needs no cleanup. A worker whose
`lambda-event-source` mapping reads a stream needs that stream in `dynamodb_access.streams` of the role it runs as,
granted in an apply before the mapping moves onto it. Moving off a hand written table policy, add
`dynamodb_access` in one apply and drop the old policy in the next, so the role is never without
its grant.

The functions are created and updated after every grant, managed policies and `dynamodb_access`
included. A VPC function's network permission therefore exists before `CreateFunction` checks it, and
anything that references an alias output waits for the grants of the role behind it.

### The deploy role: building (`AWS_DEPLOY_ROLE_ARN`)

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

### The deploy role: publishing (`deploy_policy_json`)

The publish step above needs the `deploy_policy_json` output, attached to its role in the plane
that owns that role. It is built from the function names, `arn:<partition>:lambda:<region>:<account>:function:<name>`,
not from the function resources, so a deploy job that checks for a function before publishing it
gets `ResourceNotFoundException` rather than `AccessDeniedException` while it does not exist yet. It
grants exactly:

- `PublishCode`: `lambda:UpdateFunctionCode`, `lambda:PublishVersion`, `lambda:GetFunction` and
  `lambda:GetFunctionConfiguration`, on every function and its versions (`<arn>` and `<arn>:*`).
- `MoveAliases`: `lambda:GetAlias` and `lambda:UpdateAlias`, on every function and every alias in
  `deploy_targets`, including `extra_aliases`.
- `RunCanaryDeployments`, with `canary_enabled` only: `codedeploy:CreateDeployment`,
  `GetDeployment`, `StopDeployment`, `GetDeploymentConfig`, `RegisterApplicationRevision` and
  `GetApplicationRevision` on the canary's application, deployment group and deployment config.
- `ReadArtifacts`: `s3:GetObject` and `s3:GetObjectVersion` on
  `arn:aws:s3:::<bucket>/<prefix>/*`. Lambda fetches the zip with the caller's credentials, not as
  a service. On an SSE-KMS bucket, also grant `kms:Decrypt` on the bucket key.

It grants nothing on the pruner, which runs on its own schedule.

### The Terraform run and plan roles

The apply calls `iam:CreateRole`, `iam:PutRolePolicy`, `iam:AttachRolePolicy` and
`iam:PassRole` (on the roles it creates); `lambda:CreateFunction`, `UpdateFunctionConfiguration`,
`UpdateFunctionCode` (`terraform` delivery), `PublishVersion`, `CreateAlias`, `UpdateAlias`,
`AddPermission`, `PutFunctionConcurrency` and `InvokeFunction` (the pruner under `terraform`
delivery, the settings publisher with `publish_settings_changes`);
`events:PutRule` and `PutTargets`; `logs:CreateLogGroup` and `PutRetentionPolicy`; with
`canary_enabled`, `codedeploy:CreateApplication`, `CreateDeploymentGroup` and
`CreateDeploymentConfig` and `cloudwatch:PutMetricAlarm`; the matching
deletes and tags; and, with `bootstrap_package = "artifact"` or `terraform` delivery, `s3:GetObject`
(plus `GetObjectVersion`) on the artifact. The plan reads
the same resources with `Get*`, `List*` and `Describe*` calls.

In WebbPulse-Platform the app accounts' run roles (for example `CarModPicker-Terraform`) carry
`arn:aws:iam::aws:policy/AdministratorAccess` from `run_role_policy_arns` in `locals.tf`, with no
permissions boundary. That covers every action above. The plan roles carry `ReadOnlyAccess` plus
`plan-read-gaps`, which covers the plan's reads. No change to the Platform is needed. That stops
being true if a run role is ever narrowed from AdministratorAccess.

### GitHub Environment variables

Each app repository sets these on its `staging` and `production` Environments, never at repository
scope:

| Variable | Read by | Value |
| --- | --- | --- |
| `AWS_DEPLOY_ROLE_ARN` | the build's and the publish step's OIDC step | The environment account's deploy role, with the build policy and `deploy_policy_json` |
| `LAMBDA_ARTIFACT_BUCKET` | the build's upload | The environment's artifact bucket, from WebbPulse-Platform |
| `CODEARTIFACT_DOMAIN_OWNER` | the build's token step | Account id owning the `webbpulse` CodeArtifact domain |
| `LAMBDA_DEPLOY_TARGETS` | the publish step | `jsonencode(module.<x>.deploy_targets)` |

## Logs and observability

Each function logs to `/aws/lambda/<function name>`, created by the module with
`log_retention_days` (14 by default). `log_format` (JSON by default), `application_log_level` and
`system_log_level` apply to every function.

A function that already exists has its log group already. Adopt the group with an import block in
the root module, or the first apply fails with `ResourceAlreadyExistsException`:

```hcl
import {
  to = module.api_lambda.aws_cloudwatch_log_group.this["api"]
  id = "/aws/lambda/example-production-api"
}
```

The same works for a worker, keyed by its `workers` key.

Under the Web Adapter, uvicorn is a long-lived process that serves many requests per execution
environment. Lambda freezes the environment between invocations, so an OpenTelemetry batch span
processor holding spans in memory may not export them before the freeze, or ever. Flush per
request from middleware:

```python
@app.middleware("http")
async def flush_telemetry(request, call_next):
    try:
        return await call_next(request)
    finally:
        trace.get_tracer_provider().force_flush(timeout_millis=1000)
```

On shutdown, the Web Adapter registers as an external extension; the layer ships it as
`extensions/lambda-adapter`. AWS's
[graceful-shutdown-with-aws-lambda](https://github.com/aws-samples/graceful-shutdown-with-aws-lambda)
sample says what happens then:

- "For a function with registered external extensions, Lambda supports graceful shutdown. When
  Lambda service is about to shut down the runtime, it sends a SIGTERM signal to the runtime."
- Lambda "reserves up to 300 ms" for that runtime-side cleanup when the extensions are external.
- The feature does not work on Python 3.8 through 3.11. This module runs 3.13.

The [Lambda execution environment](https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtime-environment.html)
documentation gives the Shutdown phase 2,000 ms with one or more external extensions. Lambda sends
SIGKILL to whatever has not exited by then.

`run.sh` must `exec` the server so uvicorn is the runtime process that receives the SIGTERM and
runs its shutdown handlers. A flush at that point gets a few hundred milliseconds at best, so treat
it as a backstop and keep the per-request flush.

## Version pruning

Lambda keeps every published version forever. With SnapStart on, each version is a cached snapshot,
billed for as long as it exists. The pruner is a small function this module creates. It lists each
function's aliases and versions, and keeps:

- every version any alias points at or routes weight to, `extra_aliases` included;
- every version newer than the newest aliased one, which is a publish whose alias move has not
  landed yet;
- the newest `prune_keep_versions` published versions (3 by default), for rollback.

It deletes the rest. The pruner's role may only call `lambda:DeleteFunction` on qualified ARNs
(`function:<name>:*`), so a bug in it cannot delete a function.

It runs on `prune_schedule_expression`, daily by default, whoever moves the aliases. Under
`terraform` delivery an `aws_lambda_invocation` also runs it after every apply that moves an alias.
It never fails a run. A version it could not delete is logged in its log group as a line with
`"level": "ERROR"`, and the next run tries again. Its zip is built from one file with a fixed file
mode, so its hash does not change between runs and the invocation causes no perpetual diff.

## Warm ping

Every 5 minutes, an EventBridge rule invokes the alias, not the unqualified function. It sends an
HTTP API 2.0 `GET` request for `warm_ping_path` (`/health` by default), which the Web Adapter
forwards to the application like any other request. The request never passes through API Gateway.
So the path is not exposed by it, and the call is not in the access log or the API's metrics; it
does count in the function's own invocations. Set `warm_ping_payload` to send a different event
entirely, or `warm_ping = false` to turn it off.

## Moving an existing function onto this module

- Import the log group (above), or delete it first.
- To keep an existing function rather than create a new one, set `function_name` (or the worker's
  `function_name`) to its name and import it, removing it from the old configuration in the same
  apply:

  ```hcl
  import {
    to = module.api_lambda.aws_lambda_function.ci_managed["api"]
    id = "example-production-api"
  }
  ```

  The function then moves to the module's role and adapter settings in that apply. An existing
  alias of the same name is imported the same way, with the id `<function>/<alias>`.
- http-api: the alias qualifier on `aws_lambda_permission` forces a replacement, so set
  `lambda_qualifier` (via `http_api_integration`) from the first apply, not later.
- Give the new permission a `lambda_permission_statement_id` different from the old permission's.
  The new grant is then created alongside the old one rather than colliding with it, and the API
  keeps invoking throughout. http-api derives the id from `var.lambda_permission_statement_id`,
  suffixed `-<key>` for non-default integrations. It stays stable as integrations are added, so an
  id pinned at the start never moves.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Prefix of every derived name, up to 54 characters | required |
| `artifact` | `{ s3_bucket, s3_key, s3_object_version, source_code_hash }` from the artifacts workflow; under `ci` delivery the bootstrap zip only with `bootstrap_package = "artifact"`, otherwise just the deploy job's bucket and key prefix | required |
| `code_delivery` | `ci` (the deploy job publishes) or `terraform` (each apply publishes) | `"ci"` |
| `bootstrap_package` | What `ci` delivery creates functions from: `placeholder`, a module-built zip needing nothing in S3, or `artifact`, the existing object | `"placeholder"` |
| `function_name` | API function name; null for `<name>-api` | `null` |
| `deploy_artifact_s3_prefix` | S3 prefix `deploy_policy_json` grants reads under; null for the bootstrap key's directory | `null` |
| `handler` | Startup script at the zip root; a Python `module.attribute` when the adapter is off | `"run.sh"` |
| `web_adapter_layer_arn` | Web Adapter layer; null turns the adapter off | `arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28` (1.0.1, as in the python-lambda-base image) |
| `web_adapter_port` | `AWS_LWA_PORT`, the port the app binds | `8080` |
| `web_adapter_readiness_check_path` | `AWS_LWA_READINESS_CHECK_PATH`, polled until the app answers | `"/health"` |
| `runtime` | Managed runtime; SnapStart needs `python3.12` or later | `"python3.13"` |
| `architectures` | Exactly one of `["arm64"]` or `["x86_64"]`; x86_64 also needs the `LambdaAdapterLayerX86` layer | `["arm64"]` |
| `memory_size` | API function memory in MB, 128 to 10240 | `1024` |
| `timeout` | API function timeout in seconds; 29 is the HTTP API ceiling | `29` |
| `ephemeral_storage_size` | API function `/tmp` in MB, 512 to 10240 | `512` |
| `description` | API function description | `null` |
| `environment_variables` | API environment, merged over the adapter's, and the base of each worker's; each merged environment must be under 4096 bytes as JSON | `{}` |
| `layers` | Further layer ARNs after the adapter's; at most 4 with the adapter on, 5 without | `[]` |
| `reserved_concurrent_executions` | API function reserved concurrency; null for none | `null` |
| `snapstart` | SnapStart on the API function's published versions | `false` |
| `lambda_permission_statement_id` | Statement id passed to http-api in `http_api_integration`; null lets http-api derive one | `null` |
| `workers` | Map of worker functions; see the shape below | `{}` |
| `api_role` | API role: `name`, `additional_policy_arns`, `inline_policies`, `secret_arns`, `kms_key_arns`, `kms_via_services`, `permissions_boundary`, `dynamodb_access` | `{}` |
| `worker_role` | Role of every worker without a `role` of its own, same fields | `{}` |
| `tracing_mode` | `Active`, `PassThrough`, or null to omit the block; set adds the X-Ray grants | `null` |
| `vpc_config` | `{ subnet_ids, security_group_ids }` for every function; set adds the ENI grants | `null` |
| `log_retention_days` | Retention of every log group the module creates | `14` |
| `log_format` | `JSON` or `Text` | `"JSON"` |
| `application_log_level` | Minimum application log level, `JSON` only | `null` |
| `system_log_level` | Minimum platform log level, `JSON` only | `null` |
| `alias_name` | Alias on every function that serves traffic | `"live"` |
| `check_live_alias` | Warn on plan when the API alias's live version differs from this configuration under `ci` delivery | `true` |
| `publish_settings_changes` | Publish and move the aliases in the apply when only settings changed; `ci` delivery only | `false` |
| `settings_publisher_function_name` | Settings publisher function and role name; null for `<name>-settings` | `null` |
| `canary_enabled` | Shift the API alias to new versions through CodeDeploy, rolling back on alarm; `ci` delivery only | `false` |
| `canary_steps` | `{ type = "canary" or "linear", percentage, interval_minutes }` | `{ type = "canary", percentage = 10, interval_minutes = 5 }` |
| `canary_alarm_thresholds` | `{ error_rate_percent, p99_alarm, p99_duration_ms, period_seconds, evaluation_periods }` | `{ 5, true, 10000, 60, 1 }` |
| `canary_alarm_names` | Further alarms that roll a canary back, at most 8 | `[]` |
| `warm_ping` | Invoke the API alias on a schedule with a synthetic request | `true` |
| `warm_ping_schedule_expression` | Warm ping schedule | `"rate(5 minutes)"` |
| `warm_ping_path` | Path of the synthetic `GET` | `"/health"` |
| `warm_ping_payload` | Whole JSON event to send instead of the generated request | `null` |
| `prune_versions` | Create the version pruner | `true` |
| `prune_keep_versions` | Newest versions the pruner always keeps, on top of aliased ones | `3` |
| `prune_schedule_expression` | Pruner schedule | `"rate(1 day)"` |
| `pruner_function_name` | Pruner function and role name; null for `<name>-prune` | `null` |
| `tags` | Extra tags on every resource the module creates | `{}` |

```hcl
workers = map(object({
  function_name                  = optional(string)          # <name>-<key>
  handler                        = string                    # worker.sh, or module.attribute
  web_adapter                    = optional(bool, false)     # true for a FastAPI consumer on the adapter
  memory_size                    = optional(number, 1024)
  timeout                        = optional(number, 60)      # up to 900
  ephemeral_storage_size         = optional(number, 512)
  environment_variables          = optional(map(string), {}) # merged over environment_variables
  inherit_api_environment        = optional(bool, true)      # false: own variables plus the adapter's only
  reserved_concurrent_executions = optional(number)          # opt-in, for capping a stream consumer
  snapstart                      = optional(bool, false)
  description                    = optional(string)
  extra_aliases                  = optional(list(string), [])
  sqs_visibility_timeout_seconds = optional(number)          # superseded by lambda-event-source; checked >= 6 x timeout
  role                           = optional(object({ ... })) # own role, same fields as worker_role; unset: shared role
}))
```

## Outputs

| Name | Description |
| --- | --- |
| `function_name` | API function name |
| `function_arn` | API function ARN, unqualified |
| `code_delivery` | `ci` or `terraform` |
| `version` | Version the API alias pointed at when Terraform last read it |
| `alias_name` | Alias name; http-api's `lambda_qualifier` |
| `alias_arn` | API alias ARN |
| `alias_invoke_arn` | API alias invoke ARN; http-api's `lambda_invoke_arn` |
| `http_api_integration` | `{ lambda_function_name, lambda_invoke_arn, lambda_qualifier, lambda_permission_statement_id }` |
| `log_group_name` | API function log group name |
| `log_group_arn` | API function log group ARN |
| `role_name` | API role name |
| `role_arn` | API role ARN |
| `worker_role_name` | Shared worker role name, null without workers |
| `worker_role_arn` | Shared worker role ARN, null without workers |
| `workers` | Per key: `function_name`, `function_arn`, `alias_arn`, `alias_invoke_arn`, `version`, `extra_alias_arns`, `role_name` and `role_arn` (the role it runs as), `log_group_name`, `http_api_integration` |
| `deploy_targets` | Function name to the alias names the deploy step moves |
| `deploy_policy_json` | The deploy step's policy |
| `dynamodb_access_policy_json` | The policy each role's `dynamodb_access` renders, keyed `api`, `worker`, or `worker-<key>` for a worker with its own role; a role with none is absent |
| `dynamodb_access_policy_arns` | ARN of each role's `<role name>-dynamodb-access` managed policy, keyed the same way |
| `canary` | `{ application_name, deployment_group_name, deployment_config_name, function_name, alias_name, alarm_names }` for the deploy job, null when `canary_enabled` is off |
| `warm_ping_rule_arn` | Warm ping rule ARN, null when `warm_ping` is off |
| `warm_ping_input` | The event the warm ping sends, null when `warm_ping` is off |
| `pruner_function_name` | Pruner function name, null when `prune_versions` is off |
| `pruner_log_group_name` | Pruner log group name, null when `prune_versions` is off |
| `settings_publisher_function_name` | Settings publisher name, null when `publish_settings_changes` is off |
| `settings_publisher_log_group_name` | Settings publisher log group name, null when `publish_settings_changes` is off |

## Gotchas

- The pinned adapter layer is in us-west-2 and for arm64. A function in another region or on
  x86_64 needs that region's `LambdaAdapterLayerArm64` or `LambdaAdapterLayerX86` ARN in
  `web_adapter_layer_arn`. Otherwise the apply fails, because Lambda refuses a layer from another
  region.
- Under `ci` delivery, the `version` output and the alias versions in state lag the deploy job, and
  that is expected. A plane apply never moves an alias back.
- Wire everything that invokes the functions to an alias, not the unqualified ARN. An invoke of the
  unqualified function runs `$LATEST`, which skips SnapStart, and a permission on one does not
  cover the other.
- SnapStart with the Web Adapter has not been tried with these apps. The snapshot would be taken
  with uvicorn already listening. Leave `snapstart` off until a staging function proves it. With it
  on, each publish waits while Lambda initialises the code and takes the snapshot, so the deploy
  step's waiter takes minutes. Code that fails at init then fails the publish rather than the
  first request.
- The readiness and warm ping paths must answer without a dependency call and without
  authentication. No authorizer runs on a direct invoke, and a readiness check that waits on a
  database holds up every cold start.
- A worker's default name `<name>-<key>` must fit in 64 characters; set `function_name` when it
  does not.
