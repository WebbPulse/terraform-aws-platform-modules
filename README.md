# terraform-aws-platform-modules

Reusable Terraform modules for running web products on AWS: HTTP APIs on Lambda, single-page
frontends on CloudFront, DynamoDB tables, sign-in, secrets, email, alarms, CI deploy roles and more.
Every [WebbPulse](https://github.com/WebbPulse) product builds its infrastructure from them, so a
fix to a shared pattern is written once.

It is one repository with one semver tag and many submodules. Each tag is published as
`platform-modules/aws` to the WebbPulse module registry at `terraform.webbpulse.com`, which needs a
token. [WebbPulse-Platform](https://github.com/WebbPulse/WebbPulse-Platform) owns this repository.

## Consuming a module

```hcl
module "gate" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/staging-access-gate"
  version = "~> 2.0"
  # ...
}
```

The `version` constraint applies to the whole repository: a tag covers every submodule. A
two-segment constraint such as `~> 2.0` or `~> 2.60` floats across the rest of 2.x, so it picks up
every later minor release on the next plan. The examples in the module READMEs are written that way.
Write `~> 2.60.0` to hold a minor and take patch releases only.

The WebbPulse products pin an exact version on each module block instead, such as `2.104.0`, and
move it in a pull request. Different modules in one product can therefore sit on different releases,
and the plan on that pull request is the place to notice a behavior change.

[`CHANGELOG.md`](CHANGELOG.md) records what each release changed and, for a minor, whether an
existing consumer's plan stays empty.

## Modules

| Module | What it is |
| --- | --- |
| [`modules/staging-access-gate`](modules/staging-access-gate/) | Cognito sign-in plus CloudFront signed cookies and an HTTP API origin-verify authorizer, gating a staging site to an allow-list of emails. |
| [`modules/spa-frontend`](modules/spa-frontend/) | Private S3 bucket behind a CloudFront distribution with OAC, optional alias records, and an optional `access_gate` object that wires in the staging access gate's origins and behaviors. |
| [`modules/http-api`](modules/http-api/) | API Gateway HTTP API in front of a Lambda: routes, access logging, default stage, optional custom domain, and the gate's authorizer plus execute-api shutoff when asked. |
| [`modules/github-actions-role`](modules/github-actions-role/) | GitHub Actions OIDC provider and deploy role with a statement-list inline policy rendered byte-identically to the hand-written originals, and presets in attached managed policies. |
| [`modules/staging-dns`](modules/staging-dns/) | A `staging.<domain>` hosted zone plus its NS delegation in the parent zone through an `aws.parent` provider alias. |
| [`modules/app-baseline`](modules/app-baseline/) | Per-application account baseline: a resource group, a Cost Explorer anomaly monitor and subscription, and a map of monthly budgets with email notifications. |
| [`modules/lambda-artifacts-bucket`](modules/lambda-artifacts-bucket/) | Versioned private S3 bucket for CI-built Lambda zips with noncurrent-version expiry, optional SSE, and an optional placeholder object. |
| [`modules/lambda-function`](modules/lambda-function/) | An API Lambda's role, log group and function with tracing, logging config and code-drift ignore rules; code arrives as a local zip, an S3 object or the module-built placeholder, IAM attachments stay in the app. |
| [`modules/lambda-api`](modules/lambda-api/) | One zip-packaged API Lambda per app behind the Lambda Web Adapter, served through a `live` alias that http-api invokes, plus a `workers` map on the same zip with extra aliases. Code ships from CI by default (`deploy_targets`, `deploy_policy_json`) or per apply. Creates the `-api` and `-worker` execution roles and an optional role per worker, a pruner keeping aliased and recent versions, a warm ping, optional SnapStart and VPC. |
| [`modules/dynamodb-access-policy`](modules/dynamodb-access-policy/) | Resource-free builder of a Lambda role's DynamoDB grant from `read_write`, `read_only` and `streams` table ARN lists, shared by `lambda-function` and `lambda-api`. |
| [`modules/lambda-placeholder-package`](modules/lambda-placeholder-package/) | Builds the placeholder zip, a Web Adapter server that refuses every invocation, that `lambda-api` and `lambda-function` create functions from before their first CI deploy. |
| [`modules/lambda-event-source`](modules/lambda-event-source/) | A map of Lambda event source mappings from SQS queues, DynamoDB streams and Kinesis streams to a function or alias ARN, with partial batch responses, filters, batching, retries, an on failure destination, per-queue `maximum_concurrency`, and one least privilege inline policy per mapping on the target's role. |
| [`modules/acm-certificate`](modules/acm-certificate/) | DNS validated ACM certificate whose validation records are written through a separate `aws.records` provider, so cross-account zones work. |
| [`modules/dynamodb-tables`](modules/dynamodb-tables/) | An application's DynamoDB tables as one map: keys, GSIs, TTL, PITR, deletion protection, optional streams and encryption. |
| [`modules/api-alarms`](modules/api-alarms/) | SNS topic with email subscriptions plus CloudWatch alarms for Lambda errors and throttles, either per function or summed across a function per domain, HTTP API 5xx and integration latency, and DynamoDB throttles either as one alarm per environment or one per table. Application errors from the logs are split from telemetry export failures so a dropped trace does not page as a failed request. |
| [`modules/api-cost-breaker`](modules/api-cost-breaker/) | Closes one HTTP or WebSocket API when its request count passes a trip point or a monthly limit, keeps named routes working, and reopens it after a cool-down. Its outputs carry the live throttles, so an apply never reopens a closed API. |
| [`modules/app-secrets`](modules/app-secrets/) | A map of Secrets Manager secrets in five shapes (generated, given, JSON, placeholder, empty), written write-only so no value enters state, with opt-in operator-owned JSON keys that survive a version bump and a ready-made read policy for the app role. |
| [`modules/operator-config`](modules/operator-config/) | One free Standard SSM `String` parameter per app and environment holding an operator-owned JSON object of private non-secret config, seeded `{}` with `ignore_changes` and exposed decoded, for inputs such as `ses_verified_recipients`. |
| [`modules/codeartifact`](modules/codeartifact/) | One CodeArtifact domain and its repositories, with the domain and repository policies that let CI in the application accounts read and two publisher roles write, plus ready-made IAM statements for the consumer side. |
| [`modules/ecr-repository`](modules/ecr-repository/) | An application's container registry as one map: one ECR repository per domain, immutable commit-SHA tags, scan on push, and a lifecycle policy that keeps storage flat. |
| [`modules/identity`](modules/identity/) | A product's identity layer for the shared identity standard: KMS RSA signing keys with an ordered rotation list, the ten identity DynamoDB tables with the key schemas the `webbpulse.identity` package requires, the signing and table IAM grants, an optional API Gateway JWT authorizer, and a ready to merge `IDENTITY_*` environment map. |
| [`modules/vpc-public`](modules/vpc-public/) | A VPC with public subnets only: internet gateway, one public route table, a locked down default security group and an egress-only task security group, with no NAT gateway and optional free S3 and DynamoDB gateway endpoints, so a task launched on demand reaches ECR and the AWS APIs over its own public IP. |
| [`modules/s3-bucket`](modules/s3-bucket/) | A general purpose private bucket: public access block, bucket owner enforced ownership, versioning, SSE-S3 or a KMS key it takes or creates, a TLS-only policy, optional lifecycle rules, EventBridge notifications and CORS, plus read-only and read-write policy documents scoped to the bucket and its key. |
| [`modules/s3-download-cutoff`](modules/s3-download-cutoff/) | Pauses signed downloads from one bucket when bytes or requests pass a limit, by attaching a deny policy to the roles that read it. Alerts at half of a limit and on a pause, and reopens only through a reviewed `reopen_generation` change. |
| [`modules/step-functions`](modules/step-functions/) | A Standard state machine from a caller-supplied definition with substitutions, its execution role with a caller-supplied statement list plus the vended logging grant, a log group with retention, log level and execution-data toggles, optional X-Ray tracing, and a ready-made policy for a caller that starts executions and completes task tokens. |
| [`modules/sqs-queue`](modules/sqs-queue/) | A queue and the dead letter queue behind it: a redrive policy with a max receive count, a visibility timeout checked against the consuming Lambda's own timeout, SSE-SQS by default or a KMS key, optional FIFO, a redrive allow policy naming this queue as the only source, and an optional queue policy granting a list of producer roles `sqs:SendMessage`. |
| [`modules/tenant-foundation`](modules/tenant-foundation/) | The shared multi-tenant foundation for a product and environment: exactly one pooled KMS key with rotation off, a key-store table of per-org KEKs with 7-day PITR and no backups whose item delete crypto-shreds an org, a key-service policy with no key creation or deletion grants, an opt-in tenant-access role confined to the org in its session tag, and the Stripe billing webhook endpoint (an out-of-band SecureString signing secret, its reader policy and the URL to register). |
| [`modules/transaction-search`](modules/transaction-search/) | X-Ray Transaction Search for one account and region: the CloudWatch Logs resource policy X-Ray puts span events under, the CloudWatchLogs trace segment destination, the Default indexing rule, and an optional adoption of the reserved `aws/spans` log group so its retention is managed. |
| [`modules/ses-identity`](modules/ses-identity/) | A product's transactional SES v2 setup: a configuration set, one sending identity as a domain with Easy DKIM or a single address, an optional custom MAIL FROM, feedback attributes, an optional SNS event destination, the DKIM and DMARC records, and the explicitly listed recipient identities a sandboxed account needs. Authors resources only; sandbox and production access stay out of band. |
| [`modules/ses-mail-domain`](modules/ses-mail-domain/) | One domain's SES mail DNS: a domain identity with Easy DKIM, a custom MAIL FROM with its MX and SPF, an apex SPF with extra includes, DMARC, and an apex MX to SES inbound behind a cutover flag. Writes every record, only the DKIM CNAMEs, or none through an `aws.records` provider, and outputs every record as data for a zone owned elsewhere. |
| [`modules/ses-forwarder`](modules/ses-forwarder/) | The SES inbound mail forwarder Lambda: drops spam, virus and DMARC failures from the receipt verdicts, logs what its report-only spam rules would hold, reads the raw message from the receipt rule's S3 prefix, routes by address or catch-all domain from an SSM document edited without a deploy, rewrites From to a verified address with the sender's name and `via <label>` and Reply-To to the sender, and sends through SES v2 raw content with a notice in place of anything over 40 MiB. |
| [`modules/ecs-fargate`](modules/ecs-fargate/) | A cluster with Container Insights off and a map of Fargate task definitions for on-demand tasks: arm64 by default, a log group and task role per task, one shared execution role whose secret read grants are derived from the task map, and a ready-made `ecs:RunTask` policy with the `iam:PassRole` that call needs. No services, no load balancers, no scheduling. |
| [`modules/status-page`](modules/status-page/) | A product status page with nothing billed at rest: spa-frontend bucket and distribution, a generator Lambda that re-renders on each component's CloudWatch alarm state changes and on a schedule, an on-demand incidents table, and an IAM-authenticated Function URL for operator incident notes. The handler code ships from webbpulse-python. |
| [`modules/stripe-billing`](modules/stripe-billing/) | A product's Stripe account as code through Stripe's own provider: products, flat, graduated and metered prices, billing meters, a customer portal configuration and manual tax rates, plus the per-environment restricted key pattern. The webhook endpoint is registered by hand against tenant-foundation's URL since 2.83.0. |

Each module README carries its purpose, a minimal example, the full inputs and outputs tables, and
a "Gotchas" section. Anything longer lived, such as the `moved` blocks that adopted an existing
application's resources, is in the git history and in `CHANGELOG.md`.

## Layout

```
modules/<name>/         one module per directory: *.tf, README.md, tests, and any runtime code it ships
examples/<name>-<case>/ consumer examples, validated in CI and shown by the registry
shared/                 code more than one module packages, such as the identity authorizer Lambda
node-test-deps/         the npm packages the staging-access-gate node tests load in CI
versions.tf             the root module; it declares no resources
.github/scripts/        the CI helpers that pick the affected modules and repoint examples at a checkout
```

Each module directory has its own `versions.tf`, its own README with inputs and outputs, and its own
tests. A module that composes others, such as `status-page`, references its siblings by relative path
(`../spa-frontend`), and `http-api` and `staging-access-gate` read the authorizer from `shared/` the
same way. Those paths resolve inside the one registry package a tag publishes, so a consumer always
gets the siblings from the same release. CI's affected-module resolver follows those paths, so
changing a sibling also tests every module that embeds it.

The module READMEs are written by hand. Change the inputs and outputs tables in the same pull request
as the variables and outputs.

## Testing

CI runs on every pull request and ends in the required check `all-checks-passed`. It checks
formatting, validates and tests the modules and examples a change affects, and runs the shared
Terraform lint, dependency pin, workflow lint and code standards checks.

To check one module locally, with no AWS credentials or registry token:

```bash
terraform fmt -recursive -check
cd modules/sqs-queue
terraform init -backend=false
terraform validate
terraform test
```

Most tests are `*.tftest.hcl` files that run against mocked providers or dummy credentials. Modules
that ship Lambda or CloudFront code can also have Python or Node tests, and
[`terraform-ci.yml`](.github/workflows/terraform-ci.yml) has the exact command for each.

An example names its module by registry address, so `terraform init` there needs a registry token. CI
avoids that by running `python3 .github/scripts/local_module_override.py examples/<name> .` first.
That script rewrites the example's files in place to point at the checkout, so do not commit its
output.

## Releasing

1. Title the pull request `<KEY-N>: <sentence>, release X.Y.Z` and add a `CHANGELOG.md` entry for
   that version.
2. Merge it to `main`. [`release.yml`](.github/workflows/release.yml) reads the version from the
   commit subject and tags that commit `vX.Y.Z` through the WebbPulse Release GitHub App. Nobody
   pushes a tag by hand. A commit without the suffix releases nothing.
3. The registry ingests the new tag.

Semver applies across the repository: removing or renaming a module input or output in any submodule
is a major bump for the whole repo. The ruleset on `main` is managed by WebbPulse-Platform.

## Adding a module

Create `modules/<name>/` with `versions.tf`, `variables.tf`, `outputs.tf`, a README and tests, and an
example under `examples/`. Add a row to the table above and add the directory to the `terraform-lint`
list in `terraform-ci.yml`, unless the module needs a provider alias from its caller. There is nothing to register: the registry lists every directory under
`modules/` of the tagged commit.

## License

Source available under the [PolyForm Strict License 1.0.0](LICENSE). It is not open source.
