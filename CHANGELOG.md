# Changelog

One tag covers every submodule in this repository, so this file is per release, not per module.
Each entry names the modules a release touched. The latest three releases are written out in full.
Everything older is a one line summary, and the tag message plus the GitHub release stay the
authoritative record for them.

An entry marked **no plan change** is one an existing consumer can take without reviewing a diff.

## 2.81.0

Targets 2.81.0.

### `staging-access-gate`: invitations never carry a password

Security fix (PLAT-597). Every gate user was created with Cognito's invitation, whose template must
contain `{####}`, the temporary password, so every invited address received a working credential in
plaintext email. Watchlamp staging's invitations on 2026-12-11 were the reported case.

Users are now created with `message_action = "SUPPRESS"`, so Cognito sends nothing. A new confirm
Lambda, `<name>-access-gate-confirm`, runs once per user through `aws_lambda_invocation`: it
generates a random 64 character password inside the function, sets it as the permanent password,
and returns only the username and what it did. The user starts `CONFIRMED` with a verified email,
and no user password is in the plan, the state or the invocation result. On first visit the user
chooses **Forgot your password?** on the hosted UI, enters the single-use code Cognito emails, and
sets a password; the login Lambda is unchanged. Forgot-password needs a `CONFIRMED` user, which is
why users are confirmed rather than left in `FORCE_CHANGE_PASSWORD`.

The confirm Lambda acts only on a user in `FORCE_CHANGE_PASSWORD` and leaves any other status
alone, so it never overwrites a password someone chose. Rejected alternatives: a `random_password`
on `aws_cognito_user.password` stores the password in state (SEC-56), and aws provider 6.75.0 has no
write-only password argument on `aws_cognito_user`; passwordless email OTP needs managed login
version 2 and an SES sending identity in every consumer account.

The pool no longer sets an `invite_message_template`. `invite_login_url`, `invite_email_subject`,
`invite_email_message` and `invite_sms_message` are deprecated and ignored. They still accept
values, including `{####}`, so no caller breaks, and a non-null value raises the
`deprecated_invite_inputs_are_unset` check warning. Their `{username}` and `{####}` validations are
gone.

Consumer plan, for an existing gate:

- `aws_cognito_user_pool.this`: **update in place**, removing the invitation template.
- **Create**: `aws_lambda_function.confirm`, `aws_iam_role.confirm`,
  `aws_iam_role_policy.confirm` (`cognito-idp:AdminGetUser` and `AdminSetUserPassword` on the
  pool), `aws_cloudwatch_log_group.confirm`, and one `aws_lambda_invocation.confirm["<email>"]` per allowed address.
- `aws_cognito_user.allowed`: **no change**; `message_action` is in `ignore_changes`.

Nothing is replaced and no pool is recreated. The apply invokes the confirm Lambda once per existing
user: a user who already set a password is untouched, and a user still in `FORCE_CHANGE_PASSWORD`
from an emailed invitation has that temporary password replaced, so the emailed one stops working,
and signs in through the forgot-password steps. The apply role needs `lambda:InvokeFunction` on the
new function.

## 2.80.0

Targets 2.80.0.

### `app-secrets`: a plan never reads a secret's value

**No plan change** to any resource (PLAT-579). `json_preserve_unmanaged` and kept `json_generate`
entries read the secret's current version through an ephemeral `aws_secretsmanager_secret_version`,
and Terraform opened that ephemeral at plan time as well as at apply, so every plan made a
`GetSecretValue` call. Speculative plans run on pull requests in public repositories under a plan
role that must not read application secrets, and Flagvane's staging plans failed on
`flagvane-staging/app`.

The ephemeral now takes its `secret_id` only when `terraform.applying` is true. During a plan the
`secret_id` is unknown, so Terraform skips opening the ephemeral and the write-only blob plans as
unknown; the apply reads the live keys and writes exactly what it wrote before. `terraform.applying`
cannot gate the instance count, because `for_each` and `count` reject ephemeral values, which is why
the gate sits on the argument instead. An unchanged `version` still plans no change, because the
provider moves a write-only version only on `secret_string_wo_version`. A broken live blob now fails
at apply instead of at plan.

The module's own plan calls are `ListSecrets` and `ListSecretVersionIds` for the preserve lookups.
Refreshing state is separate: the aws provider reads every existing `aws_secretsmanager_secret` with
`DescribeSecret` and every existing `aws_secretsmanager_secret_version` with `GetSecretValue`, so a
plan that refreshes a managed version still needs `GetSecretValue` on that secret.

## 2.79.0

Targets 2.79.0.

### Code scanning findings resolved

**No plan change** (PLAT-553). No module or example changes, so there is no in-place update or
replacement for any consumer. The only code change is in the `staging-access-gate` Node tests: the
patterns that pull inline `<script>` and `<style>` bodies out of the gate's own pages now accept
attributes, any case and whitespace before the closing `>`, which clears the two CodeQL
`js/bad-tag-filter` findings and makes the CSP hash check count every inline block rather than only
the exact lowercase form.

Every other open finding is a deliberate default that an existing test already pins, and goes to
SEC for dismissal with its reason:

- X-Ray tracing stays off where a function has no `tracing_mode` input, and `lambda-api` keeps it
  opt-in: tracing runs on OTel to Spanwake and X-Ray bills past its free tier. `lambda-function`
  already defaults to `Active`.
- `identity` signing keys are asymmetric, which KMS cannot rotate automatically; its MFA key and the
  `s3-bucket` key rotate by default through an input the scanner does not read. `tenant-foundation`
  keeps rotation off on its pooled key by Tyler's PLAT-241 decision and rotates on demand.
- DynamoDB tables use the free AWS owned key, and `dynamodb-tables` takes a KMS key through
  `server_side_encryption`.
- CloudFront distributions on the default certificate cannot set a minimum TLS version;
  `spa-frontend` already applies `TLSv1.2_2021` whenever a custom certificate is in use.
- `ecr-repository` defaults to `IMMUTABLE`; `MUTABLE` is an explicit per-repository opt-in.
- `release.yml` passes `secrets: inherit` because the release-tag App key is an Environment secret
  that a caller cannot name.

## 2.78.0

`lambda-api`: a new `ci` alias reads its function's published version after the apply, so a deploy
publishing mid-apply no longer fails it (PLAT-547). No plan change.

## 2.77.0

Every module and example passes the org `terraform-lint` gate (PLAT-329). No plan change.

## 2.76.0

`github-actions-role`: Lambda deploy ARNs accept a trailing-wildcard function prefix such as
`function:<product>-staging-*` (PLAT-549). No plan change for existing callers.

## 2.75.0

`http-api`: `e2e_reader_policy_statements` output carrying the e2e suite's gateway route and access
log reads in the `github-actions-role` statement shape (PLAT-233). No plan change.

## 2.74.0

`lambda-api`: opt-in weighted canaries through CodeDeploy that roll the alias back on alarm, and the
`ci` alias ignores `routing_config` (PLAT-263). No plan change at the default.

## 2.73.0

`spa-frontend`: `missing_objects_return_404 = true` grants CloudFront `s3:ListBucket` so a missing
key returns a real 404 instead of a 403 (PLAT-401). No plan change at the default.

## 2.72.0

`http-api`: `identity_jwt_depends_on` takes scalar attributes only; a whole module or resource value
fails validation, because it pulled `lambda-api`'s live-alias check into a Terraform Cycle (PLAT-540).
No plan change for a root that already passes scalars.

## 2.71.0

`spa-frontend`: the default response headers policy adds Permissions-Policy, COOP and CORP and drops
the `Server` header (SEC-51). Plan change: an in-place update of the module's response headers policy.

## 2.70.0

`lambda-function`: `bootstrap_package = "placeholder"` starts a function from the placeholder zip
`lambda-api` uses, now shared through the new `lambda-placeholder-package` module (PLAT-514). No plan
change at the defaults.

## 2.69.0

`acm-certificate`: `validation_record_domains` validates a subset of the names, `wait_for_validation`
can skip waiting for issuance, and `unvalidated_domain_validation_options` lists the records left to
the caller (PLAT-495). No plan change at the defaults.

## 2.68.0

`staging-access-gate`: the gate's own redirects, 401s and login pages send HSTS, a strict CSP,
Permissions-Policy, COOP, COEP, nosniff and no-referrer (SEC-47). Plan change: in-place updates of
the gate function and the login Lambda's code.

## 2.67.0

`dynamodb-access-policy`: a new resource-free module builds the DynamoDB grant that `lambda-function`
and `lambda-api` now share (PLAT-308). No plan change.

## 2.66.0

`lambda-api`: a check block, `api_live_alias_serves_current_configuration`, warns when the live
alias serves an older configuration than `$LATEST` under `code_delivery = "ci"` (PLAT-276). No plan
change; a root whose own `terraform test` loads the module must override the read or set
`check_live_alias = false`.

## 2.65.0

`lambda-api`: a new `bootstrap_package` input, defaulting to a module-built `placeholder`, so the first
apply needs no seeded S3 object (PLAT-171). No plan change for existing functions.

## 2.64.1

`identity`: the MFA grant's purpose condition admits `oauth-provider-token` as well as the MFA
purpose, so purges can revoke provider tokens (PLAT-139). Plan change: in-place MFA policy updates.

## 2.64.0

`staging-access-gate`: `ci_reader_policy_statements` grants `lambda:GetFunction` on the gate's
authorizer, and a new `authorizer_function_arn` output (PLAT-446). No plan change inside the module.

## 2.63.0

`github-actions-role`: the inline policy is `create_before_destroy`, so moving statements into
presets keeps every grant live through the apply (PLAT-439). No plan change.

## 2.62.0

`spa-frontend`: an optional `not_found_page_path` serves a real 404 page for prerendered sites
(PLAT-435). No plan change.

## 2.61.0

`dynamodb-tables`: each `tables` output value gains `global_secondary_indexes`, every index's keys
and projection known at plan time for `terraform test` (PLAT-426). No plan change.

## 2.60.0

`stripe-billing`: new module, one product and environment's Stripe account as code through
`stripe/stripe` 0.4.0, paired with `tenant-foundation` for the webhook secret (PLAT-403). No plan
change.

## 2.59.0

`ses-forwarder`: `trusted_sender_domains` excuses an SES spam verdict for authenticated mail from
listed domains (PLAT-406). Plan change: one in-place update of the forwarder Lambda.

## 2.58.0

`status-page`: new module, a product status page driven by CloudWatch alarms, composing
`spa-frontend`, `lambda-function`, `dynamodb-tables` and `api-alarms` (PLAT-360). No plan change.

## 2.57.0

`identity` `attach_identity_role_policies`; `lambda-function` event source retargeting and, with
`lambda-api`, `dynamodb_access`; `github-actions-role` zip smoke invoke, `codeartifact_read` and
`lambda_artifact_upload` presets; `dynamodb-tables` per-table PITR recovery period. No plan change.

## 2.56.0

`tenant-foundation`: the pooled per-product tenant KMS key, the KEK key-store table and the
key-service policy (PLAT-244). Plan change: adds the key, alias, table, policy and attachments.

## 2.55.0

`tenant-foundation`: new module with the Stripe webhook signing secret as an out-of-band SSM
SecureString, its reader policy and the webhook URL (PLAT-244). No plan change.

## 2.54.0

`lambda-event-source`: per-source `function_name` and `function_qualifier` on each `event_sources`
entry plus a `function_targets` output (PLAT-221); `sqs-queue`: a `visibility_timeout_seconds`
output. No plan change.

## 2.53.0

Targets 2.53.0.

### `ses-identity`: the configuration set no longer drifts on `delivery_options`

**No plan change once taken; it clears a diff.** With `tls_policy` null the module left
`delivery_options` out of `aws_sesv2_configuration_set.this`, but SES returns `DeliveryOptions` for
every configuration set and the provider reads it back as a block with `max_delivery_seconds = 0`,
so every plan showed `delivery_options { max_delivery_seconds = 0 -> null }` and applying never
cleared it (PLAT-225). The module now always writes the block, with `tls_policy` inside it and
`max_delivery_seconds` unset, which matches what the provider reads back. A consumer whose plans
show that hunk, such as CarModPicker, plans no change to the configuration set after the bump.
Consumers that set `tls_policy` see no difference.

## 2.52.0

Targets 2.52.0.

### `github-actions-role`: presets move into attached managed policies

**Plan change, permissions unchanged.** Every enabled preset now renders into its own
customer-managed policy, `<role_name>-lambda-image-deploy`, `-lambda-zip-deploy`, `-ecr-push` or
`-spa-deploy`, attached to the role, instead of joining `policy_statements` in the inline policy
(PLAT-293). The preset statements keep their sids, actions and resources, so the role's effective
permissions do not change. Expect a plan that only moves statements: per enabled preset one
`aws_iam_policy` and one `aws_iam_role_policy_attachment` to add, and an in place update of
`deploy-permissions` that drops the preset statements. A role with presets and no
`policy_statements` instead destroys its inline policy. The inline policy depends on the
attachments, so on apply the managed grants land before the inline policy shrinks.

This keeps the inline policy under IAM's 10240-character limit, which the Standupless staging deploy
role exceeded at 10,656 characters with `lambda_zip_deploy` and its CodeArtifact statements.

New inputs, both defaulting to empty, so a consumer with no presets plans no change:

- `managed_statements`, the `policy_statements` shape, renders into `<role_name>-managed-statements`
  attached to the role. Use it for large statement sets.
- `additional_policy_arns`, `list(string)`, attaches consumer-owned or AWS managed policies. They
  attach by position, so append new ARNs at the end.

New output `managed_policy_arns`, keyed by preset name or `managed_statements`. The plan now fails
on an inline policy over 10240 characters or a managed policy over 6144, rather than mid-apply, and
a check warns when the module would attach more than IAM's default 10 policies to the role. A
`policy_statements` sid that matches a preset sid is no longer rejected, since the two now live in
different policy documents.

## 2.51.0

Targets 2.51.0.

### `github-actions-role`: `lambda_zip_deploy` preset

**No plan change.** New `lambda_zip_deploy` input (default null), `{ function_arns = list(string) }`,
for deploy jobs that publish a zip to a Lambda function and move its alias, as the `lambda-api`
deploy job does (PLAT-234). It adds one `LambdaZipDeploy` statement granting `lambda:GetFunction`,
`GetFunctionConfiguration`, `UpdateFunctionCode`, `PublishVersion`, `GetAlias` and `UpdateAlias` on
each function ARN and on `<arn>:*`, which covers its versions and aliases. The ARNs must be
unqualified, there is no wildcard function, and no `lambda:InvokeFunction`. It replaces the
statement WebbPulse-Terraform and CarModPicker each wrote by hand for their `-api` and `-worker`
functions. From `lambda-api`, pass
`concat([module.lambda_api.function_arn], [for w in values(module.lambda_api.workers) : w.function_arn])`
or ARNs built from the function names. The artifact `s3:GetObject` grant in `lambda-api`'s
`deploy_policy_json` is not part of the preset.

## 2.50.0

Targets 2.50.0.

### `staging-access-gate`: ready-made CI reader statements and the `spa-frontend` gate object

**No plan change.** Two new outputs replace what every product wrote by hand (PLAT-155).

`ci_reader_policy_statements` is a list in the `github-actions-role` `policy_statements` shape:
`ReadGateParameters` grants `ssm:GetParameter` on the origin verification and signing key
parameters, and `DecryptGateParameters` grants `kms:Decrypt` on the key `alias/aws/ssm` resolves to,
with `kms:ViaService` set to `ssm.<region>.amazonaws.com`. The KMS resource is never `*` or
`key/*`. Consumers write `concat(..., flatten(module.<gate>[*].ci_reader_policy_statements))`. The
module now reads `data.aws_kms_alias.ssm`, after the gate's parameters exist, so the alias resolves
in a new account; a consumer's first plan shows the statements as known after apply.

`spa_frontend_access_gate` is the object `spa-frontend`'s `access_gate` input takes: the seven gate
fields plus `session_required_path`, which equals what `spa-frontend` derives itself. The origin
verification secret stays out so the object is not sensitive. Consumers write
`access_gate = one(module.<gate>[*].spa_frontend_access_gate)`, and `merge()` in `login_origin_id`
where their distribution already names the login origin. The `spa-frontend-with-access-gate`
example now uses it.

## 2.49.0

Targets 2.49.0.

### `lambda-event-source`: per-mapping SQS visibility check

**No plan change.** New `function_timeout_seconds` (default null) and, per SQS mapping,
`queue_visibility_timeout_seconds` (default null) and `minimum_visibility_multiplier` (default 6, at
least 1). With both timeouts set the plan fails unless the queue's visibility timeout is at least
the multiplier times the function timeout, and the error names each short queue. One worker fed by
several queues can lower the multiplier for the one queue that does not need six times its timeout,
which the per-worker `lambda-api` input cannot express. Both settings are refused on a stream.

### `lambda-api`: `kms_via_services` and name-derived deploy ARNs

`api_role` and `worker_role` take `kms_via_services` (default null). When set, `DecryptWithKeys`
carries a `kms:ViaService` condition naming `<service>.<region>.amazonaws.com` for each entry; null
leaves the grant as it was. `deploy_policy_json` now grants on ARNs built from the function names
and the current partition, region and account, bare and `:*`, and the alias grant on
`<name>:<alias>` for each entry of `deploy_targets`, instead of on the function and alias resource
ARNs. The deploy job's `get-function` on a function that does not exist yet then answers
`ResourceNotFoundException`, which it skips, rather than `AccessDeniedException`. The rendered
policy is the same set of ARNs for existing functions, so consumers attaching it see no diff once
the functions exist. The module now reads `aws_partition`, `aws_region` and `aws_caller_identity`.
Per-worker `sqs_visibility_timeout_seconds` keeps working and is documented as superseded by the
`lambda-event-source` check.

Each worker takes `inherit_api_environment` (default true, **no plan change**). False leaves the
top-level `environment_variables` out of that worker, which then carries only its own
`environment_variables` plus the Web Adapter variables when `web_adapter` is true. The existing
check that fails the plan when a function's merged environment passes 4096 bytes as JSON now has
worker tests too.

The `lambda-api` README now documents seeding the artifact: the bootstrap object must exist before
the first apply, and a publish step can copy the build to `lambda/<artifact-name>/bootstrap.zip`
when that key is missing, for example with the Artifacts `python-lambda-zip.yml`
`seed-bootstrap-key` input (PLAT-157).

## 2.48.0

Targets 2.48.0.

### `lambda-event-source`: new module

Event source mappings from SQS queues, DynamoDB streams and Kinesis streams to a function or a
qualified alias ARN, one call taking a map of sources. Each mapping gets partial batch responses by
default, filter patterns, batch size and window, and on a stream the starting position, bisection,
bounded retries, record age, `parallelization_factor`, `tumbling_window_in_seconds` and an SQS or
SNS on failure destination. On SQS, `maximum_concurrency` sets the mapping's `scaling_config` and is
the recommended cap on a worker's concurrency; a stream consumer is capped with the worker's
reserved concurrency and `parallelization_factor` instead. A least privilege inline policy per
mapping is attached to `role_name` and ordered before the mapping. Built for the `lambda-api`
worker alias.

### `identity`: alias targets for the users stream, and grants for the lambda-api roles

**No plan change** with the defaults: plans of the WebbPulse-Terraform, CarModPicker and Standupless
identity blocks are byte identical before and after. `identity_function_qualifier` (default null)
appends an alias to `identity_function_name`, which already accepts an alias ARN, so the users stream
mapping can follow the `lambda-api` worker alias. `users_stream_lwa_pass_through_enabled` (default
true) leaves `AWS_LWA_PASS_THROUGH_PATH` out of `identity_environment` when false, for a stream that
no longer goes through the API function's adapter. `additional_identity_roles` (default empty)
attaches the table, signing and MFA grants to further roles, the `<app>-api` and `<app>-worker`
roles a `lambda-api` product runs under, and the one entry with `users_stream = true` takes the
stream read grant from `identity_role_name`. Each entry's optional `grants` set, any of `"tables"`,
`"signing"` and `"mfa"` and all three by default, narrows what that role gets, so a purge-only
worker takes `grants = ["tables"]` plus the stream read and no KMS signing or MFA grant; an unknown
grant name fails validation. New outputs `users_stream_function_name` and
`users_stream_event_source_mapping_function_arn`. Moving a stream to the worker is an in-place
update of the mapping; the identity README has the three lines to change.

## 2.47.0

Targets 2.47.0.

### `http-api`: per-route authorizers and cached Lambda authorizers

**No plan change** for a consumer that sets neither new input. A `routes` entry gains `authorizer`
(default null): `"NONE"`, `"identity_jwt"` for the identity authorizer, or a key of the new
`lambda_authorizers` map (default empty), which creates named REQUEST authorizers with their own
invoke permissions. An entry with `identity = true` runs the identity Lambda authorizer function
built from `identity_jwt`, so `api_key_prefixes`, `jwks_url` and `signing_public_keys` are now
accepted in native mode when such an entry exists. Each entry takes `result_ttl_seconds` (default
0, uncached) and `identity_sources`, required for any TTL above 0. Routes that carry `wpk_` style
API keys can now sit behind a cached Lambda authorizer keyed on `$request.header.Authorization`
while browser-only routes stay on the native JWT authorizer. A marked route that selects a named
authorizer keeps its address, so the switch is an in-place `authorizer_id` update. A native or
lambda mode identity authorizer is no longer created when every route that would use it selects a
named authorizer instead. `identity_jwt_route_keys` keeps its meaning and shape. New outputs:
`lambda_authorizer_ids` and `route_authorizers`. A new check warns when an entry declares
`identity_sources` and `cors_configuration` is null, because preflights would then 401 (PLAT-127).

### `ses-forwarder`: new module, the SES inbound mail forwarder

A new module shipping a Python 3.13 arm64 Lambda that an SES receipt rule invokes after its S3
action. It drops a message whose spam, virus or DMARC verdict is `FAIL`, reads the raw message
from `<mail_object_prefix><messageId>`, maps each recipient by exact address, then `@domain`, then
a default, through a JSON routing document in an SSM `String` parameter that Terraform seeds from
`routes` and `default_destinations` and then leaves to the operator (`ignore_changes`, cached per
container for `routes_cache_seconds`), rewrites From to `"<sender name> via <from_label>"
<from_address>` with the original From as Reply-To unless one exists, strips Return-Path, Sender,
Message-ID and DKIM-Signature, and sends through SES v2 raw content with an optional configuration
set. A message over `max_message_bytes` (at most 40 MiB) is replaced by a notice naming its S3
location. The role is limited to its own log group, `s3:GetObject` under the prefix,
`ssm:GetParameter` on the routing parameter and `ses:SendRawEmail` on the forwarding identity and
configuration set; SES may invoke the function only from this account, optionally one rule. The
header rewrite is ported from arithmetric/aws-lambda-ses-forwarder (MIT). **No plan change** for
existing consumers.

### CI: module pytest suites

The resolver gains a `python` output, true when `ses-forwarder` is affected, and a `python-tests`
job runs that module's pytest suite on Python 3.13, the same way `node-tests` runs the
`staging-access-gate` suite. `all-checks-passed` now also waits on it.

## 2.46.0

Targets 2.46.0.

### `lambda-api`: new module for zip monolith API functions **no plan change**

One zip-packaged API Lambda per app, behind the Lambda Web Adapter layer (pinned to 1.0.1) with a
`run.sh` handler, plus a `workers` map of functions on the same zip, each with its own handler,
timeout up to 900 s, memory, `/tmp`, environment and `extra_aliases`. python3.13 on arm64 at 1024 MB
by default.

- `code_delivery = "ci"`, the default: Terraform creates the functions unpublished from a bootstrap
  zip, then ignores code and alias versions. The deploy job publishes and moves the aliases in
  `deploy_targets`, using `deploy_policy_json`. `code_delivery = "terraform"` publishes and moves
  aliases in each apply instead.
- The module creates the `<name>-api` role and a shared `<name>-worker` role. Each gets a runtime
  policy for its own logs, plus X-Ray, VPC, secrets and KMS when asked. Per-role
  `additional_policy_arns` and `inline_policies` are also accepted.
- A pruner on a daily schedule keeps every aliased version and the newest 3.
- A warm ping invokes the alias every 5 minutes.
- Optional SnapStart and VPC.
- Log retention 14 days by default.
- The plan fails on an environment over 4096 bytes, and on an SQS visibility timeout under six
  times a worker's timeout.

New module, so no existing consumer plans anything (PLAT-126).

### `http-api`: an integration can target a Lambda alias **no plan change**

`integrations` entries take an optional `lambda_qualifier`. Set with the alias's invoke ARN, the
invoke permission is scoped to that alias, which a permission on the unqualified function does not
cover. `lambda-api`'s `http_api_integration` output carries the fields, and a pinnable statement id. Unset, the default,
the permission is unchanged (PLAT-126).

### `ses-mail-domain`: a new module for one domain's SES mail DNS

A new module, so **no plan change** for any existing consumer. It verifies a domain identity with
Easy DKIM and a custom MAIL FROM (`mail.<domain>` by default), and describes the MAIL FROM MX and
SPF, an apex SPF of `amazonses.com` plus `spf_includes`, DMARC (`p=none` with reports to
`dmarc@<domain>` by default) and an apex MX to `inbound-smtp.<region>.amazonaws.com` behind
`apex_mx_enabled`. `record_mode` decides what it writes through the required `aws.records`
provider: `all`, `dkim_only` (the three `_domainkey` CNAMEs, for a zone owned elsewhere that grants
a DKIM-only writer role) or `none`. Every record is also an output, and `external_records` collects
the ones it did not write for the zone owner to keep as data. `ses-identity` is unchanged.

## 2.45.0

Targets 2.45.0.

### `staging-access-gate`: packaged signing keys for the gate authorizer

The gate authorizer gains `identity_jwt.signing_public_keys` (default empty), the same input
http-api took in 2.44.0: PEM public keys, normally `module.identity.signing_public_keys_pem`, are
packaged into `identity_jwt_config.json` and passed to the shared verifier as `publicKeys`, so a
token whose kid matches verifies with no JWKS fetch and a cold gate authorizer no longer waits on a
cold identity function. Any other kid takes the JWKS path unchanged. A packaged key stays trusted
until the next apply, so a compromised key is rotate, then apply. With the default the only plan
change is an in-place code update of the gate authorizer, because its handler now passes
`publicKeys`; the packaged config gains no `public_keys` member and behaviour is unchanged. Setting
it plans the same in-place code update, with `public_keys` added to the packaged config.

## 2.44.0

Targets 2.44.0.

### `http-api`, `identity`: packaged signing keys for the identity Lambda authorizer

A cold lambda mode authorizer fetched the issuer's JWKS on its first call, and a cold identity
function behind it outlasted the 4 second fetch timeout, so the call took about 8 seconds or was
denied. `identity_jwt.signing_public_keys` (default empty) packages PEM public keys with the
function; the shared verifier parses them at init and verifies a token whose kid matches, derived
as base64url SHA-256 of the DER SubjectPublicKeyInfo like webbpulse.identity, with no fetch. Any
other kid takes the JWKS path unchanged. `identity` gains the `signing_public_keys_pem` output to
feed it, read with `kms:GetPublicKey` at plan time. A packaged key stays trusted until the next
apply, so a compromised key is rotate, then apply. Until a consumer sets `signing_public_keys`,
the only plan change is an in-place code update of the lambda mode authorizer and the
`staging-access-gate` authorizer, which package the shared verifier; behaviour is unchanged.

## 2.43.0

Targets 2.43.0.

### `http-api`: the default access log identifies the caller

The default `access_log_format` gains five fields, so a request can be attributed without matching
IPs and timestamps: `jwtSub` and `jwtSid` (`$context.authorizer.claims.sub` and `.sid`, from the
native JWT authorizer), and `lambdaSub`, `lambdaSid` and `authSource`
(`$context.authorizer.sub`, `.sid` and `.auth_source`, from the shared identity Lambda authorizer).
`sid` is the session id the identity service stamps on the access token. A field the authorizer
that ran did not set logs `-`, so an unauthenticated route shows `-` in all five. No email, token or
API key is logged. A consumer that passes its own `access_log_format` is unaffected.

### `staging-access-gate`, `http-api`: flat identity keys in the Lambda authorizer context

`$context.authorizer.<key>` cannot address a key containing a dot, so the shared identity
authorizer now adds flat `sub`, `sid` and `auth_source = bearer` keys next to the existing
`jwt.claims*` keys, and a passed-through API key bearer is admitted with
`context = { auth_source = api_key }` instead of no context. What a backend reads is unchanged:
`jwt.claims` is untouched and an API key bearer still carries no claims.

Plan effect: every consumer on the default format plans an in-place `aws_apigatewayv2_stage`
access log format update; a `staging-access-gate` consumer and an `identity_jwt` lambda mode
consumer also plan an in-place authorizer function code update (PLAT-73).

## 2.42.0

Targets 2.42.0.

### `spa-frontend`: `/.well-known/` passes through the viewer request function

Both viewer request templates now return a request under `/.well-known/` unchanged, ahead of the
extensionless rewrite, so `/.well-known/apple-app-site-association` is served from S3 instead of
as `/.well-known/apple-app-site-association/index.html`, which fell back to the SPA shell. Paths
with an extension such as `/.well-known/terraform.json` were already untouched. No adopter serves an
SPA route under `/.well-known/`, so this is on for everyone with no input. Plan effect: every
adopter that sets `viewer_request_function` plans an in-place `aws_cloudfront_function` code
update, and one behind a `staging-access-gate` plans the same update on the gate function, since it
wraps `viewer_request_handler_js`. A consumer on `viewer_request_function_arn` plans nothing.
Pair it with `spa-deploy.yml@v3` from v3.25.0, which uploads the file as `application/json`
(PLAT-63).

## 2.41.0

Targets 2.41.0.

### `transaction-search`: Application Signals retention and a span sample ratio **no plan change**

New `adopt_application_signals_log_group` (default false) puts `/aws/application-signals/data`
under management at `application_signals_log_group_retention_in_days` (default 30). AWS creates that
group with no retention, so it grows forever; like `aws/spans` it needs a consumer-side `import`
block gated on the flag, documented in the module Gotchas. New `span_sample_ratio` (default null)
publishes `WEBBPULSE_OTEL_SAMPLE_RATIO` through a new `otel_environment_variables` output for the
`lambda-function` module, so staging can export a fraction of its traces while prod keeps its own
setting. New output `application_signals_log_group_arn`. With the defaults nothing plans (PLAT-59).

## 2.40.0

Targets 2.40.0.

### `staging-access-gate`: document required MFA **no plan change**

Docs only. The `mfa_configuration` description and a new Gotcha spell out what `ON` does: TOTP is
the only factor, no SMS factor can exist, a user without an authenticator enrolls through the hosted
UI's `MFA_SETUP` step at their next sign-in, live cookie sessions run to `session_hours`, and
`identity_jwt` tokens and API keys are unaffected. The default stays `OPTIONAL` (TF-102).

### `staging-access-gate`: structured sign-in log line, log group outputs

The login Lambda's `session issued` line is now one JSON object with `event: "gate_sign_in"`, the
email, host, next path, the viewer `ip` from `CloudFront-Viewer-Address` and the `user_agent`.
New outputs `login_log_group_name` and `login_log_group_arn` let a consumer subscribe to it, which
WebbPulse Terraform does to email the owner on a sign-in from a new device or address (TF-104).
The plan updates the login function in place, since its code changed. No input changes.

## 2.39.0

Targets 2.39.0.

### `lambda-function`: an opt-in runtime baseline policy **no plan change**

Every product hand wrote the same runtime statements next to each function. Four new inputs build
them into one inline policy, `runtime-baseline` by default (`runtime_baseline_policy_name`):
`enable_log_write` grants `logs:CreateLogStream` and `logs:PutLogEvents` on the function's own log
group, `enable_xray` grants `xray:PutSpans` and `xray:PutSpansForIndexing` for the X-Ray OTLP
endpoint, `app_secret_arns` grants `secretsmanager:GetSecretValue`, and `kms_key_arns` grants
`kms:Decrypt`, conditioned on `kms:ViaService` when `kms_via_services` is set. The policy exists only
when one of them asks for a statement, so a caller that sets none plans nothing new. New output:
`runtime_baseline_policy_json` (PLAT-37).

### `lambda-function`: event source gaps **no plan change** except one bug fix

`dynamodb_stream_event_sources` gains `maximum_record_age_in_seconds`, optional and null, so a
stream consumer wired by hand (CarModPicker) can move onto the module with its record age cap
intact. `sqs_event_sources` now also accepts `maximum_batching_window_in_seconds`, the resource
argument's own name and the one the stream map uses, as an alias for
`maximum_batching_window_seconds`; setting both fails validation. Before this release the alias was
silently dropped by object type conversion and the default of 5 applied. Plan effect: none for a
caller using `maximum_batching_window_seconds` or neither. A caller that passed
`maximum_batching_window_in_seconds` (Standupless `lambda_domain_sqs_sources`) plans an in-place
mapping update to the window it asked for (PLAT-37).

### `github-actions-role`: opt-in deploy statement presets **no plan change**

Three new inputs, each null by default, append fixed statements after `policy_statements` in the
same inline policy: `lambda_image_deploy` (`LambdaImageDeploy`, plus `LambdaSmokeInvoke` on
`invoke_function_arns` or the deployed functions), `ecr_push` (`EcrAuth`, `EcrPush`, and `EcrPull` on
`pull_repository_arns`, without `ecr:SetRepositoryPolicy`) and `spa_deploy` (`SpaSync` on each
bucket and its objects, `SpaInvalidate` on the distributions). A sid shared by a preset and a
`policy_statements` entry fails the plan. The trust policy, the immutable subject form and the
wildcard check are untouched. With every preset null the inline policy renders exactly as before
(PLAT-37).

### `ses-identity`: MAIL FROM records **no plan change**

`create_mail_from_records`, default false, writes the MX record
(`10 feedback-smtp.<region>.amazonses.com`) and the SPF TXT record (`v=spf1 include:amazonses.com
~all`) at `mail_from_domain` into `dkim_records_zone_id`, with `mail_from_record_ttl` defaulting to
300 to match the hand written records it replaces. It needs `domain`, `mail_from_domain` and the
zone, checked as a precondition (PLAT-37).

## 2.38.0

Targets 2.38.0.

### `github-actions-role`: wildcard subjects need an explicit opt-in **no plan change**

`subjects` now rejects `*` and `?`, the `StringLike` wildcards, unless the new input
`allow_wildcard_subjects` is true. `repo:ORG/REPO:*` trusts every workflow on every branch and pull
request of a repository, so a deploy role should name `environment:<env>` or
`ref:refs/heads/<branch>` claims. No adopter on `~> 2.x` passes a wildcard: WebbPulse-Terraform,
WebbPulse-Portfolio, WebbPulse-Artifacts and Standupless all name environment, branch or
pull_request claims. CarModPicker's deploy role trusts `repo:WebbPulse/CarModPicker:*` but pins
`~> 1.1`, so it is unaffected until it moves to 2.x, when it must narrow the subject or set
`allow_wildcard_subjects = true`; with the opt-in its trust policy is unchanged. A plan that does
trip the check fails validation and changes nothing (PLAT-34 L2).

### `staging-access-gate`: the user pool defaults to optional TOTP MFA

`mfa_configuration` defaults to `OPTIONAL` instead of `OFF`, with the software token factor
enabled. Cognito changes both through `SetUserPoolMfaConfig`, and neither attribute forces a new
pool in the AWS provider, so the pool updates in place and keeps its users. A user with no
registered authenticator signs in exactly as before; one who registers a TOTP authenticator is
challenged for it. Plan effect: every gate adopter that leaves `mfa_configuration` unset plans one
in-place `aws_cognito_user_pool` update (CarModPicker, Standupless, WebbPulse-Terraform,
WebbPulse-Portfolio). `mfa_configuration = "OFF"` restores the old plan (PLAT-34 L3).

### `spa-frontend`, `staging-access-gate`: opt-in signature check on the SPA shell **no plan change**

The unsigned `/index.html` behavior lets the gate's viewer-request function decide, and a CloudFront
Function cannot verify an RSA signature, so it only reads the expiry in `CloudFront-Policy`: a forged
cookie set with a future expiry was served the shell. Only the shell: the bundle sits on the signed
default behavior and the API verifies the signature itself. `access_gate` gains
`sign_spa_shell`, optional and false, which sets the gate's existing key group as
`trusted_key_groups` on the shell behavior so CloudFront verifies the signature there too. It is
opt-in because it changes what an anonymous viewer sees: `/` becomes a CloudFront 403 that serves the
sign-in-required page, which sends the viewer to login, instead of a direct 302. Leaving it unset
plans no change; setting it is an in-place distribution update (PLAT-34 L1).

### CI: actions pinned by commit SHA **no plan change**

`terraform-ci.yml` pins `actions/checkout`, `hashicorp/setup-terraform` and `actions/setup-node`
by full commit SHA, the way the WebbPulse/.github reusable workflows do. No module code changed
(PLAT-34 L7).

## 2.37.0

### `spa-frontend`: a default security headers policy on every S3 behavior, CSP report-only

`response_headers_policy_id` was dropped in `forwarded_values` mode and defaulted to null, so an
adopter that did not pass one shipped with no security headers. The module now builds
`<name>-security-headers` from the new `security_headers` input and attaches it to the default
behavior, every `public_paths` behavior and the SPA shell behavior, in both cache modes:
`Strict-Transport-Security: max-age=31536000; includeSubDomains` (preload opt-in),
`X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`,
`Referrer-Policy: strict-origin-when-cross-origin`, and an SPA baseline CSP with per-directive
source lists and `frame-ancestors 'none'`. `response_headers_policy_id` stays as the override and
now reaches the behaviors in `forwarded_values` mode too. A null
`index_cache_policies.response_headers_policy_id` now falls back to that policy instead of none.

The CSP goes out as `Content-Security-Policy-Report-Only` by default
(`security_headers.content_security_policy.mode`, `enforce` or `off` otherwise), because an
enforcing policy that misses a product's API host, inline bootstrap script or third-party scripts
blanks the page, and `~> 2.x` adopters take this release unasked. The other headers are on from the
first apply. A later minor will default to `enforce` once every adopter enforces; the module README
lists the sources each adopter needs.

Plan effect: a consumer with a null `response_headers_policy_id` plans one new
`aws_cloudfront_response_headers_policy` and an in-place distribution update (WebbPulse-Terraform,
the Portfolio company site). CarModPicker and Standupless pass the managed SecurityHeadersPolicy and
plan no change. `security_headers = { enabled = false }` restores the old plan. New input
`security_headers`; new outputs `response_headers_policy_id` and `content_security_policy` (PLAT-31).

### Docs, examples and CI: module sources point at `terraform.webbpulse.com` **no plan change**

The examples, the module READMEs and the repository README name
`terraform.webbpulse.com/WebbPulse/platform-modules/aws` instead of the HCP Terraform registry, and
`local_module_override.py` rewrites that host so CI still validates the examples against this
checkout. No module code changed.

## 2.36.0

### `staging-access-gate`, `http-api`: the identity authorizer accepts a list of audiences **no plan change**

`staging-access-gate` `identity_jwt` gains `audiences`, optional, null meaning exactly `[audience]`,
validated as a non-empty list of non-empty values. The shared `identity.js` verifier accepts a token
whose `aud` names any configured audience, so a device login token from webbpulse 0.71.0, whose
`aud` is `<issuer>/device`, passes the gate when that audience is listed. `http-api` Lambda mode
now honours its existing `audiences` too. The list travels in `identity_jwt_config.json` only when it
names an audience beyond `audience`, so a consumer that leaves `audiences` unset or equal to
`[audience]` packages the same config as before and its plan stays empty (PLAT-14).

## 2.35.0

### `identity`: the device authorization grant tables, opt in **no plan change**

`device_grant_enabled`, default `false`, adds the two tables `webbpulse.identity.device_grant_storage`
reads and writes for the RFC 8628 device authorization grant: `device-codes` keyed by
`device_code_hash` with a `KEYS_ONLY` `user_code_hash-index` GSI, and `device-grants` keyed by
`grant_id` with a `user_id-index` GSI projecting every attribute. Both carry a TTL on `expires_at`.
The key schemas are `DEVICE_GRANT_TABLES` written out, and the names follow the `<prefix>-<logical>`
rule `dynamo_device_grant_stores` resolves. The tables join the one table grant on the identity
role, so no new IAM resource appears, and `additional_table_grants` may name them while the flag is
on. No `IDENTITY_*` variable follows them.

New inputs: `device_grant_enabled` and `device_grant_tables`. New outputs: `device_grant_enabled`,
`device_grant_table_names`, `device_code_user_code_index_name` and `device_grant_user_index_name`.

## 2.34.0

### `http-api`: per-route throttles inherit the stage default **no plan change**

`route_settings` already capped a route on its own, so a product can hold `POST /api/github/webhooks`
or `ANY /api/mcp` to its own limit and raise `throttling_rate_limit` and `throttling_burst_limit`
for the rest. A field left out of an entry was written by the AWS provider as 0, which throttles the
route shut. An omitted `throttling_burst_limit`, `throttling_rate_limit` or
`detailed_metrics_enabled` now inherits the stage value; an explicit 0 still blocks the route. No
consumer sets `route_settings` today, and an empty map writes no per-route block, so the stage plans
unchanged.

### `app-baseline`: subscribe to an existing anomaly monitor **no plan change**

AWS allows one AWS services anomaly monitor per account, so an account that already has one could
not take the module's monitor. The new optional `anomaly_monitor_arn` points the subscription at an
existing monitor and skips creating one. The new output `anomaly_monitor_created` says which path
ran, and `anomaly_monitor_arn` now reports the monitor in use either way. Left null, the monitor and
subscription plan exactly as before.

## 2.33.0

### `staging-access-gate`: nested environments and configurable invite copy **plan change: in-place updates only**

A gate whose `cookie_domain` sits under another gate's, such as `staging.terraform.webbpulse.com`
under `terraform.webbpulse.com`, received the outer gate's `CloudFront-*` cookies beside its own,
and CloudFront answers 403 to any request carrying two sets. The login Lambda now expires the three
cookie names on every parent domain at `/login` and `/callback` when it sees a foreign set, the
viewer function treats a doubled cookie as no session so the browser reaches login, and the
authorizer accepts a request when any policy and signature pair under its own key pair id verifies.
Signing in to the inner gate signs the browser out of the outer one.

Three new optional inputs, `invite_email_subject`, `invite_email_message` and
`invite_sms_message`, replace the invitation copy, with validation that the Cognito placeholders
are kept. Their null defaults change the existing copy in place: it no longer calls the site
staging and names `cookie_domain` instead.

A consumer bumping without input changes sees in-place updates only: the user pool's
`admin_create_user_config` invite template, the login and authorizer Lambda code, and the gate
CloudFront function code. Nothing is replaced.

## 2.32.1

### Licence and `api-alarms` docs **no plan change**

The repository is relicensed under PolyForm Strict 1.0.0. The `api-alarms` README gains a gotcha:
mail link scanners follow the SNS unsubscribe link and drop confirmed email subscriptions, so
confirm with `--authenticate-on-unsubscribe true`.

## 2.32.0

### `api-alarms`: plan time known switches for the id driven alarms **no plan change**

The API alarms, the per function Lambda pair and the standalone Lambda errors alarm took their count
from a null test on `http_api_id`, `lambda_function_name` or `lambda_errors_alarm_function_name`.
On a fresh account `module.api.api_id` is unknown at plan, so the first plan failed with `Invalid
count argument`. Three new nullable bool inputs, `http_api_alarms_enabled`, `lambda_alarms_enabled`
and `lambda_errors_alarm_enabled`, decide those counts when set; left null they derive from the id
as before, so a consumer whose id is known sees no plan change. A consumer passing an id that can be
unknown at plan sets the matching switch to `true`. The account wide alarm name validations honour
the switches, so `lambda_alarms_enabled = false` beside a set `lambda_function_name` is accepted.

### `app-secrets`: a secret with no version no longer fails the plan **no plan change**

With `json_preserve_unmanaged`, a secret that existed with zero versions, as a cancelled apply
leaves it, failed the plan with `Iteration over null value` because the versions lookup returns
null. The lookup now counts null as no versions and the module writes the declared keys. Secrets
that have versions behave exactly as before.

## 2.31.1

### `http-api`: lambda mode admits CORS preflights **plan change for lambda mode consumers**

The lambda authorizer inherited the native authorizer's `identity_sources =
["$request.header.Authorization"]`. API Gateway answers 401 without invoking a REQUEST authorizer
when a listed source is missing, so every CORS preflight on a protected `ANY` route failed before
reaching the function, which admits `OPTIONS` itself. Lambda mode now declares no identity source
and a result TTL of 0, which API Gateway requires without one, and refuses `identity_sources` or a
non-zero `result_ttl_seconds`. Native mode is unchanged.

Consumers on lambda mode see one in-place update to `aws_apigatewayv2_authorizer.identity_lambda`
on their next plan: Standupless production is the only one.

## 2.31.0

### `spa-frontend`: `public_paths` serves named paths past the access gate **no plan change**

A new optional `public_paths` input lists CloudFront path patterns that answer anonymously on a
gated distribution. Each becomes an ordered behavior on the S3 origin, placed ahead of the gate's
behaviors, with the default behavior's cache settings but no `trusted_key_groups` and no
viewer-request function. It exists for machine-fetched discovery documents such as a Terraform
registry's `/.well-known/terraform.json`, which `terraform init` fetches with no gate session.
Without a gate nothing is rendered. The default is `[]`, so no consumer sees a plan change.

## 2.30.1

### `operator-config`: `values` reads an imported parameter **no plan change**

An operator who creates `/<prefix>/config` first, so the recipient list is in place before
Terraform reads it, adopts it with a root `import` block. The provider's import stores the live
value in `value` and leaves `insecure_value` null, and `ignore_changes` then holds it null, so the
adopting plan failed the `values` precondition with "must hold a JSON object". `values` now reads
`insecure_value` when it is set and falls back to `value` otherwise. A parameter Terraform created
reads exactly as before. Checked against CarModPicker staging: the adopting plan imports the
parameter with no change and `ses-identity` keeps its recipients.

## 2.30.0

Planned as 2.30.0, a minor release.

### `app-secrets`: operator-owned keys in a JSON blob, opt in **no plan change**

A `json` shape secret takes `json_preserve_unmanaged = true`. Every write then starts from the
secret's current live keys, read through an ephemeral `aws_secretsmanager_secret_version`, and lays
the declared `json` entries and then the `json_generate` keys on top, so a `version` bump keeps keys
an operator put out of band. `json` may be empty or omitted. Whether the secret exists and has an
`AWSCURRENT` version is checked at plan through the `aws_secretsmanager_secrets` and
`aws_secretsmanager_secret_versions` data sources, so a first write falls back to the declared keys
with no fresh account switch, and kept `json_generate` entries on such a secret follow that check
instead of `json_generate_carry_enabled`. No value reaches state or plan output.

Moving a secret over plans no change: delete the `json` entries the operator will own, add
`json_preserve_unmanaged = true`, and leave `version` alone. The version resource keeps its address
and `secret_id`, and the provider plans a write-only version only when `secret_string_wo_version`
moves. The README Gotchas carry the recipe, the one legacy state exception and how an operator
deletes a key. The shared ephemeral read is renamed from `json_generate` to `current`; ephemeral
resources hold no state, so the rename is not a change. A consumer without the flag plans nothing new.

### `operator-config`: private non-secret config an operator owns **new module**

One Standard SSM `String` parameter, `/<name_prefix>/config` by default, seeded with `{}` under
`ignore_changes` and exposed as the decoded `values` map. Refresh still copies the live value into
state, so a plan follows the operator's latest `put-parameter` while the resource plans no change,
checked against a real parameter. The first use is
`verified_recipients = try(module.config.values.ses_verified_recipients, [])`.

## 2.29.0

### `staging-access-gate` and `spa-frontend`: a refused deep link reaches login instead of a blank shell **plan change: gated distributions, their bucket policy and the login function**

CloudFront checks the gate's signed cookies before the viewer-request function runs, so on the
signed default behavior a request with no session is a CloudFront 403 the function never sees.
`spa-frontend` mapped that 403 to the SPA shell with a 200. A deep link such as `/workspaces` got
the shell, the shell's `/assets/*.js` got the shell again as `text/html`, the module script failed,
and the viewer saw a blank page with no redirect. Only `/` and `/index.html`, which ride the
unsigned shell behavior, reached the function's 302 to login. The gate README claimed the unsigned
`/index.html` behavior stopped deep links dead-ending; it did not.

With `access_gate` set, `spa-frontend` now maps 403 to the gate's new `session_required_path`
(`<auth prefix>session-required`) on the login origin, answered with a 403, and drops 403 from the
SPA fallback. That page is served by the login Lambda; it reads the refused path and query from the
address bar and replaces itself with `<auth prefix>login?next=<them>`, and the login Lambda's
existing same-site check on `next` still decides where the viewer lands. A second bounce inside 15
seconds stops on the page with a sign-in link rather than looping, and a 403 under the auth prefix
never redirects. The bucket policy gains an `s3:ListBucket` statement for the distribution so a
missing key is a 404, which still falls back to the shell for a signed-in viewer. The login
Lambda's two sign-in refusals answer 401 instead of 403 so the new mapping does not hide their
message.

A refused asset gets the page as a 403, not a 302: a custom error response cannot redirect and the
function cannot run before the signature check. Signature enforcement is unchanged, and a
signed-in viewer sees the same responses as before.

`access_gate` takes an optional `session_required_path`, defaulting to the path the gate uses, so
no consumer has to change its wiring. A distribution without `access_gate` plans no change. A gated
one plans, in place: the distribution's `custom_error_response` set (403 to the sign-in page with a
403, 404 to the shell), the bucket policy (one added statement) and the gate's login function code.
Nothing is replaced and no `moved` block is needed.

## 2.28.0

### `identity`: a target index on the share token table **plan change: share-tokens table, only when enabled**

The `share-tokens` table carried one index, `tenant_id-created_at-index`, which answers "every
share in this workspace, newest last". Products also ask the narrower question, "every share token
on this target", for a page showing what it has already shared and for revoking the lot when the
target is deleted. Neither the `token_hash` partition nor the tenant index answers it: the tenant
index would read every share the workspace ever minted and throw most of them away, which is a
scan in all but name once a workspace has shared a few hundred things.

The default `share_tokens_table` adds a second GSI, `tenant_id-target_key-index`, hashed on
`tenant_id` and ranged on `target_key`, projecting `ALL` like the tenant index, plus the
`target_key` attribute definition DynamoDB requires for it. Both names are the contract with
`webbpulse.identity.share_tokens`, which reads them as `SHARE_TOKEN_TENANT_INDEX` and
`SHARE_TOKEN_TARGET_INDEX` rather than from the environment. `target_key` is opaque to the package,
so one table serves an issue tracker's share link, an album's and a report's alike.

A new `share_tokens_target_index_name` output names it, null when the switch is off or a consumer
passed a table without that index. `share_tokens_tenant_index_name` now tells the two apart by
range key: both indexes partition on `tenant_id`, so a lookup by hash key alone would have stopped
resolving either.

A workspace with `share_tokens_table_enabled = false` plans no change at all, since nothing outside
that table's default moved. A workspace with it on gets an in place update on the one table, adding
the index and its attribute definition. DynamoDB backfills a new GSI online, so the table stays
readable and writable throughout, and the index answers queries once its backfill finishes.

## 2.27.1

### `identity`: an optional table can be named in `additional_table_grants` **no plan change**

`additional_table_grants` resolves each named table through `aws_dynamodb_table.this`, which is
keyed on every table the module creates, optional ones included. Its validation checked `var.tables`
instead, which holds only the always-on ten. So granting a second role on `api-keys`, the table
`api_keys_table_enabled` creates, was refused at plan time with "must be a key of var.tables" even
though the grant itself would have resolved correctly. The first consumer to want it was a control
plane whose runs function mints run tokens into that table, and it had no way to express the grant.

The validation now accepts a key of `tables` or an optional table whose flag is on, matching what
the resource actually creates. Naming an optional table whose flag is off is still refused, because
the table does not exist to grant. No behaviour changes for a grant that already planned.

## 2.27.0

### `http-api`: a Lambda authorizer mode that admits agent API keys **no plan change**

`identity_jwt` built API Gateway's native JWT authorizer, which rejects any bearer that is not a
JWT before the request reaches anything of ours. Products issue agent API keys with their own
prefix and verify them in process through `claims_or_api_key`, so on a native API those keys got a
401 the backend never saw. Staging had a way through, because the gate's REQUEST authorizer passes
listed prefixes on, but production has no gate and no module input could change the native
authorizer's behaviour. Agents could not reach production routes at all.

`identity_jwt` takes a `mode`, defaulting to `"native"`. Setting `mode = "lambda"` builds a REQUEST
authorizer from this module instead, switches the marked routes to `CUSTOM`, and admits a bearer
whose prefix appears in the new `api_key_prefixes` without demanding claims. Everything else about
the token path is unchanged: the same issuer, audience, expiry and RS256 checks, the same JWKS
caching with the 4000 ms fetch deadline and its single retry, and the same `authorizer.jwt.claims`
string map arriving at the integration, so a backend cannot tell the two modes apart on a token.
`api_key_prefixes` in native mode is refused at plan time rather than silently admitting nothing.

The verification is not a copy. It moved to `shared/identity-authorizer/identity.js` at the repo
root and is packaged into both this authorizer and the gate's, which keeps staging and production
on one implementation. The gate keeps its cookie, origin secret and anonymous path admission; this
authorizer has none of that.

Lambda mode costs an authorizer invocation per request, softened by a
`result_ttl_seconds` defaulting to 300 keyed on the Authorization header, so repeated
calls carrying one token cost one invocation per five minutes. Native mode has no per request
charge, so it stays the default and the right choice wherever API keys are not needed. The
trade-off, the revocation window the cache opens, and the exact inputs to flip a product are in the
module README.

The module creates the authorizer's own invoke permission, so a consumer adds nothing. Flipping an
existing product replaces its marked routes, because their `authorization_type` moves from `JWT` to
`CUSTOM`, and destroys the native authorizer.

### `staging-access-gate`: the authorizer is repackaged onto the shared source **plan change: authorizer package**

No behaviour changes and no input changes. The handler now requires the shared identity verifier
instead of carrying its own copy, so the package contents and therefore the deployed code change.
### `identity`: the share token table, opt in **no plan change**

The module had nowhere for `webbpulse.identity.share_tokens` to put a row. A product that wanted a
public read only share link, the third credential kind beside a session JWT and an API key, had to
create the table by hand and grant it separately, so the feature stayed off.

`share_tokens_table_enabled`, default `false`, adds `share-tokens` keyed by `token_hash` with a
`tenant_id-created_at-index` GSI and a TTL on `expires_at`. The key schema is `SHARE_TOKEN_TABLE`
written out: it is the package's contract, and a hash key that does not match what the store writes
fails at request time rather than at apply time. The token is stored only as a SHA-256 hash with no
clear text prefix, exactly as an API key is, so a leaked table authenticates as nobody.

The TTL is where this table differs from `api-keys`. An API key is revoked explicitly by the person
who minted it, so reclaiming one on a timer would delete a credential nobody retired. A share link
has no owner watching it, and without the TTL the table grows for as long as the product runs.
Expiry is still checked on the read path, because the sweep is not prompt.

The tenant index answers "every share in this workspace", which the `token_hash` partition cannot:
partitioning by the hash is what makes resolving a presented token one point read, and it is also
what leaves that listing unanswerable without the index. Listing and purging both query it.

The switch is independent of `oauth_server_enabled` and `api_keys_table_enabled`. The table takes
the module's existing PITR, deletion protection, billing mode and encryption settings and joins the
one table grant on the identity role, so no new IAM resource appears. No `IDENTITY_*` variable
follows it: the package reads the index name as a constant, and a variable it ignores would read as
configuration that does nothing.

New inputs: `share_tokens_table_enabled`, `share_tokens_table` and `share_tokens_table_key`. New
outputs: `share_tokens_table_enabled`, `share_tokens_table_name` and
`share_tokens_tenant_index_name`. The switch defaults off, so a consumer that says nothing plans the
same tables it planned before.

### `identity`: the OAuth 2.1 authorization server and API key tables, both opt in **no plan change**

The module created the ten tables the identity flows read and write, but not the three the
authorization server in `webbpulse.identity.oauth_server` needs, nor the one
`webbpulse.identity.api_keys` mints into. A product that wanted to host a remote MCP server had
nowhere for its clients, codes and consents to live, so the server stayed flagged off.

`oauth_server_enabled`, default `false`, adds `oauth-clients` keyed by `client_id`,
`authorization-codes` keyed by `code_hash`, both reclaimed on `expires_at`, and `oauth-consents`
keyed by `consent_id` with a `user_id-index` GSI and no TTL. The key schemas are
`OAUTH_SERVER_TABLES` written out: they are the package's contract, and a hash key that does not
match what the store writes fails at request time rather than at apply time.

These are not `oauth-states` and `oauth-links`. Those two are the social login side, where the
package is an OAuth *client* against Google and GitHub. The three new ones are the server side.

`api_keys_table_enabled`, default `false`, adds `api-keys` keyed by `key_hash` with
`user_id-created_at-index` and `tenant_id-created_at-index`. The tenant index answers "every key in
this workspace", which the `key_hash` partition cannot and the user index answers only one person
at a time; without it a multi-tenant admin page is a table scan. The two switches are independent:
a product can mint API keys without hosting an MCP server.

Both sets of tables take the module's existing PITR, deletion protection, billing mode and
encryption settings and join the one table grant on the identity role, so no new IAM resource
appears. `authorization-codes` turns PITR off the way `login-attempts` does, since every row lives
at most ten minutes and is deleted by the exchange that spends it.

Creating the tables does not turn the package's own flag on. `IDENTITY_MCP_OAUTH_ENABLED` and
`IDENTITY_MCP_RESOURCE_URL` reach the function only when `oauth_server_mcp_resource_url` is set as
well, because `build_identity_router` raises at startup when the flag is on and no
`oauth_server_stores` was passed. Infrastructure that flipped the flag by itself would turn a
missing product argument into a function that will not boot.

New outputs: `oauth_server_enabled`, `oauth_server_table_names`, `consent_user_index_name`,
`api_keys_table_enabled`, `api_keys_table_name`, `api_keys_user_index_name` and
`api_keys_tenant_index_name`. Both switches default off, so a consumer that says nothing plans the
same ten tables it planned before.

### `transaction-search`: the X-Ray Transaction Search wiring becomes a module **new module**

Three products carried byte-identical `transaction_search.tf`: the CloudWatch Logs resource policy
X-Ray puts span events under, the `CloudWatchLogs` trace segment destination, the `Default`
indexing rule, and the `adopt_spans_log_group` bootstrap dance around the reserved `aws/spans`
group. All of it moves here.

`adopt_spans_log_group` defaults to false, which is the safe value for a fresh account: `aws/spans`
is reserved, X-Ray creates it on the first span export, and an `import` block whose target does not
exist is a plan time error. The partition, account and region now come from the provider rather
than from hardcoded strings and a `var.aws_region`.

An adopting product's plan is empty once the four `moved` blocks in the module README are in place,
one per resource, because every address changes. The `import` block stays in the product's root
module, since Terraform allows `import` only there; a consumer setting `adopt_spans_log_group` also
writes the import against `module.<name>.aws_cloudwatch_log_group.spans`, as the README shows. CarModPicker additionally drops the
`moved` block it carried for the pre-`for_each` spans group; that move is already applied in its
state. The module pins aws provider >= 6.46, above the repository floor, for the two X-Ray
resources.

### `ses-identity`: the transactional SES setup becomes a module **new module**

CarModPicker, Standupless and Portfolio each hand-rolled a configuration set, a domain identity with
Easy DKIM, a custom MAIL FROM, feedback attributes and the `ses_verified_recipients` loop, with
Portfolio additionally writing DKIM and DMARC records and a send grant. The union is one module.

The module authors resources only. It has no input that requests SES sandbox removal or production
access, and recipient identities are created from the explicit `verified_recipients` list and from
nothing else. `manage_account_vdm_attributes` and `vdm_options_enabled` are separate because the
first is account scoped and the second is per configuration set.

An adopting product's plan is empty for the identity, MAIL FROM, feedback and recipient resources
given the `moved` blocks in the module README. It is **not** empty for tags: the originals wrote a
different `Name` per resource and the module writes one `tags` map across the set and the identity,
so expect a tag-only diff on those two. Portfolio's DKIM, DMARC and IAM resources stay in the
product, since they are written through its `aws.dns` provider alias.

### `spa-frontend`: the viewer-request function can be built here **no plan change**

`viewer_request_function` takes `{ domain, canonical_host }` and renders the canonical host redirect
plus the SPA URI rewrite that CarModPicker and Standupless had each copied into their own
`cloudfront_functions/` directory. `canonical_host` is `apex`, `www` or `none`. The existing
`viewer_request_function_arn` keeps working unchanged and the two are mutually exclusive, refused by
a precondition. A consumer that does not set `viewer_request_function` plans no change.

A product adopting it does **not** get an empty plan: the executable logic is byte-identical to what
both deploy today, but the shared template's comments are worded once for both redirect directions
rather than per product, and `code` is a tracked attribute, so the apply republishes the function
with identical behaviour. The new `viewer_request_handler_js` output feeds a staging-access-gate's
input of the same name so a gated distribution keeps wrapping the application handler.

## 2.26.1

### `staging-access-gate`: the authorizer covers a cold JWKS fetch **plan change: authorizer function and package**

The authorizer aborted its JWKS fetch after 2000 ms. A cold identity Lambda takes about 1850 ms to
serve the key set, so the first authorized call against a cold JWKS cache and a cold identity
backend lost the race, logged `access token rejected: JWKS unavailable: This operation was
aborted`, and denied a valid token. The caller saw a 403 with `authorizerError=Forbidden`.

The fetch deadline is now packaged in `identity_jwt_config.json` as `jwks_fetch_timeout_ms` rather
than read from the environment, and `identity_jwt` takes an optional `jwks_fetch_timeout_ms`
defaulting to 4000. It has to be between 500 and 10000, and a value without at least 4 seconds of
headroom under the function timeout is refused by a precondition at plan time rather than timing
the invocation out in production.

A failed fetch is retried once inside the same invocation, only when the retry's own deadline still
fits the budget, which covers the common case of a cold identity function that is warm by the
second attempt. A fetch that fails both times still fails closed, unchanged.

The authorizer function timeout goes from 5 to 10 seconds, so a fetch that runs to its own deadline
and retries still leaves time to verify the signature. Both the function and its package change, so
an apply replaces the deployed code.

## 2.26.0

### `staging-access-gate`: API key bearers can pass through on identity JWT routes **no plan change**

A route behind the gate that requires an identity access token denied every bearer that did not
verify as a JWT, so a product whose routes admit both humans and agents could not put an agent's
`wpk_` API key on the same route as a human's token. The only way through was a second route, which
splits one handler's path in two and duplicates the authorization in the product.

`identity_jwt` takes an optional `api_key_prefixes`, a list of bearer token prefixes defaulting to
empty. It is packaged into `identity_jwt_config.json` as `api_key_prefixes`, and on an enforced
route a bearer starting with one of them is allowed with no claims context, for the function to
verify itself through `webbpulse.identity.scopes.claims_or_api_key`. Empty keeps today's behaviour
exactly: any non-JWT bearer is denied. A missing bearer, and a bearer matching no prefix that does
not verify, are still denied, and the gate credential check still runs first. An authorizer package
built before this release has no `api_key_prefixes` key, which reads as empty and keeps failing
closed.

A prefix may not be empty, since that matches every bearer, and may not start with `ey`, since that
is where a JWT header's base64url begins and such a prefix would pass real access tokens through
unverified. Both are variable validations.

Only routes whose handlers verify the key in process belong on an API that sets prefixes. A handler
reading `identity_subject` sees no claims and fails closed with a 401.

## 2.25.1

### `app-secrets`: a fresh account can plan a kept `json_generate` entry **no plan change**

`keep = true` declares an ephemeral `aws_secretsmanager_secret_version` on the secret, and on a
first apply the same run that creates the secret also reads it. The read has nothing to find, so
the run stops with `reading AWS Secrets Manager Secret Versions Data Source (<null>): couldn't find
resource` after most of the estate is already created. Standupless staging hit it with 110 of 111
resources built. The only way through was to ship `keep = false`, apply, then ship `keep = true`
and apply again, which costs two product commits per fresh account.

Whether the secret has a version yet cannot be known at plan time, so it comes in as
`json_generate_carry_enabled`, a boolean defaulting to true. True is the historic behaviour and an
existing consumer's plan is empty. False mints every kept entry fresh, exactly as `keep = false`
does, declares no ephemeral read at all, and still writes the version, so a fresh account lands in
one apply. A consumer passes a literal false on the first apply and true afterwards, wired from the
same switch that gates the function images, for example `bootstrap_image_tag != ""`.

Flipping the switch back to true without bumping `version` plans no change. `secret_string_wo` is
write-only, so the blob is never in state to diff and `secret_string_wo_version` is the only
attribute that moves the resource; the stored value stays whatever the first apply minted until a
`version` bump republishes it.

## 2.25.0

### `step-functions`: the definition is validated after substitution, so a placeholder can be a number or a list **no plan change**

`definition` was checked for valid JSON and for a `States` object before `definition_substitutions`
were applied, with the placeholders swapped for the literal `PLACEHOLDER` first. That reads every
`${...}` as a string, so a placeholder standing where the Amazon States Language wants a number or
an array was rejected at plan: `"TimeoutSeconds": ${TimeoutSeconds}` and
`"Subnets": ${SubnetIdsJson}` are not valid JSON until the substitution has happened. The only way
through was to drop the module's substitution and render the definition with `templatefile` in the
caller instead, which is what the Terraform control plane's root had to do.

The two checks now run on the substituted definition and live on the state machine resource as
`precondition` blocks, because a variable `validation` cannot read another input. `templatestring`
substitution is unchanged and still documented as textual, so a value carrying a bare quote is
still caught, now as invalid JSON after substitution rather than before it. A definition with no
placeholders validates exactly as before, and the error messages are the same sentences.

A consumer passing numeric or list substitutions can now hand them to `definition_substitutions`
with `tostring(...)` and `jsonencode(...)` and let the module do the substitution.

### `ecs-fargate`: the set of task policies is derived from the task keys **no plan change**

`aws_iam_role_policy.task` took its `for_each` from a map built by filtering the rendered statement
lists, so the keys of the collection were computed from statement contents. It now keys on
`task_keys_with_policies`, a set derived from `var.tasks` alone, and looks the statements up by
key. Which tasks get a policy was always answerable from the task map on its own, and deriving it
that way keeps the `for_each` keys independent of anything a statement names. The rendered
documents are byte-identical and the resource addresses are unchanged, so a consumer's plan is
empty.

### `http-api` and `staging-access-gate`: counts a fresh account can plan **no plan change**

A first apply in an empty account creates the hosted zone and the HTTP API in the same run that
reads their ids, and Terraform refuses a `count` derived from an unknown value with `Invalid count
argument` rather than deferring it. `http-api` now takes `dns_record_enabled` and
`staging-access-gate` takes `http_api_attached`, both booleans defaulting to null, which keeps the
historic derivation from `zone_id` and `http_api_id` so a consumer that sets neither plans exactly
as before. A consumer bootstrapping a fresh account passes a literal from a switch it already knows,
its custom domain or staging gate flag, and the zone, the alias record, the API and the gate
authorizer land in one apply. The id stays required through a resource `precondition`, checked at
apply time so an unknown id does not fail the plan.

`http-api` also accepts an API with no `integrations` when it has no `routes` and no
`default_integration`. That is the bootstrap shape: the API, its stage, log group and custom domain
exist before any function image does, and a later apply with the image tag adds the backends and
their routes. A route naming an integration that is not declared is still refused.

### `lambda-function`: DynamoDB stream event sources **no plan change**

`lambda-function` takes an optional `dynamodb_stream_event_sources` map, the stream counterpart of
`sqs_event_sources`. Each entry needs a `stream_arn` and may set `batch_size` (100),
`starting_position` (`LATEST`), `maximum_batching_window_in_seconds` (0), `filter_patterns` (a list
of JSON filter strings), `bisect_batch_on_function_error` (true), `maximum_retry_attempts`,
`on_failure_destination_arn` and `enabled` (true). An entry creates an
`aws_lambda_event_source_mapping` and, unless `attach_role_policies` is off, an inline policy
granting the four stream read actions on that stream plus a send or publish grant on the failure
destination when one is given. The map key names the mapping in state, so renaming a key destroys
and recreates the mapping and the new one starts from `starting_position`. A table ARN in place of
a stream ARN is rejected at plan time, because `CreateEventSourceMapping` would reject it on the
create call otherwise. Empty, the default, creates nothing, so an existing consumer's plan is empty.

## 2.24.0

### `lambda-function`: SQS event sources, and `sqs-queue` for the queues behind them **no plan change**

`lambda-function` takes an optional `sqs_event_sources` map. Each entry needs a `queue_arn` and may
set `kms_key_arn`, `batch_size` (10), `maximum_batching_window_seconds` (5),
`function_response_types` (`["ReportBatchItemFailures"]`), `filter_criteria` (`[]`),
`maximum_concurrency` and `enabled` (true). An entry creates an `aws_lambda_event_source_mapping`
and, unless `attach_role_policies` is off, an inline policy granting exactly `sqs:ReceiveMessage`,
`sqs:DeleteMessage` and `sqs:GetQueueAttributes` on that queue, plus `kms:Decrypt` on its key when
one is given.

A wired queue also sets `AWS_LWA_PASS_THROUGH_PATH` and `APP_EVENTS_PATH` from the new `events_path`
input, `/events` by default, the way `identity` already does for its users stream, so an SQS batch
reaches the FastAPI app on a route the application mounts. One input feeds both variables, because
the adapter's path and the application's must not drift. Neither variable is emitted when no queue
is wired, so an existing consumer's plan stays empty.

`attach_role_policies` cannot be false while `sqs_event_sources` is non-empty, for the reason
`identity` refuses it for streams: `CreateEventSourceMapping` checks the function role can read the
source during the create call, and the mapping is created here. A `precondition` also rejects a
queue whose ARN region differs from the provider's, since an event source mapping is regional.

New `sqs-queue` module. A queue with a dead letter queue behind it, a redrive policy with
`max_receive_count`, SSE-SQS by default or a KMS key on both queues, optional FIFO with the `.fifo`
suffix appended to both names, a redrive allow policy naming this queue as the dead letter queue's
only source, and a `producer_role_arns` list granting `sqs:SendMessage` and `sqs:GetQueueUrl`.
Outputs cover both queues' ARNs, URLs and names.

Passing `consumer_timeout_seconds` validates at plan time that `visibility_timeout_seconds` is at
least six times it, the rule Lambda documents for an SQS event source. That is what stops the queue
handing one message to a second invocation while the first is still working on it.

The provider rejects `sqs_managed_sse_enabled` alongside `kms_master_key_id` even when one is null,
so the module leaves the managed setting out entirely when a key is given. A test covers it.

## 2.23.0

### `vpc-public`: a VPC with public subnets only, for tasks that run on demand **no plan change**

New module. A VPC, an internet gateway, one public route table and a public subnet per
availability zone, with DNS support and hostnames on. No NAT gateway, no private subnets, and no
VPC endpoints unless asked for, of which only the free S3 and DynamoDB gateway endpoints are
offered.

The shape follows from the cost. A NAT gateway bills about 32 USD per month per zone before a byte
moves through it, which on a control plane running a handful of short Fargate tasks a day costs
more than everything else in the account. A public IP on the task costs nothing and reaches ECR
and the regional AWS endpoints the same way. The consequence a caller has to know is that
`assign_public_ip` must be true on such a task: there is no other route off the VPC, and a task
without one does not fail fast, it sits in PENDING and times out pulling its image. An ECR pull
over a public IP is authorized through the task execution role, not through a VPC endpoint.

Two security groups come with it. The VPC default security group is adopted and left with no
rules, because AWS creates it allowing all traffic between its own members and leaving it
unmanaged means anything launched without an explicit group silently gets that allowance. The
task security group has all egress on every protocol and no ingress; egress is not narrowed to
TCP 443 because that also blocks DNS on UDP 53, and a task that cannot resolve a name never opens
a connection.

Flow logs are optional and off, since a VPC carrying only short lived task traffic would pay
CloudWatch Logs ingestion for records nobody reads. When on they default to `REJECT`.

### `s3-bucket`: a general purpose private bucket with scoped policy documents **no plan change**

New module. Public access block, bucket owner enforced ownership, versioning on, encryption with
SSE-S3 or a KMS key the module takes or creates, a TLS-only bucket policy, and optional lifecycle
rules, EventBridge notifications and CORS. It publishes `read_only_policy_json` and
`read_write_policy_json`, scoped to the bucket, its objects and its key, with no `s3:*` in either.

The bucket is meant to hold Terraform state, config tarballs and a module registry, so nothing is
expired by default and there is no artifact-specific behaviour: no placeholder object and no fixed
lifecycle rule, unlike `lambda-artifacts-bucket`, which keeps both because it has exactly one job.

The load-bearing constraint is state locking. The S3 backend's native lockfile, `use_lockfile` from
Terraform 1.11, is a plain `PutObject` of `<key>.tflock` carrying an `If-None-Match` header and no
encryption header, so a bucket policy deny that inspects request headers on `s3:PutObject` breaks
lock acquisition rather than state writing, and the run fails with an AccessDenied that names no
condition. `enable_deny_unencrypted_uploads_policy` therefore defaults to false and the only
default statement is the TLS-only deny, which triggers on `aws:SecureTransport` alone. A test
asserts the default policy holds no header-conditioned deny and no `s3:PutObject` deny at all.

A created key rotates yearly, takes the 30 day deletion window, and gets a policy granting the
account root `kms:*` plus any named extra principals. The root statement is not decorative: an IAM
policy has no effect on a KMS key unless the key policy delegates to IAM, so a key without it
cannot be fixed afterwards.

### `step-functions` and `ecs-fargate`: new modules for on-demand orchestrated tasks **no plan change**

Two modules for the shape a serverless control plane needs: a Step Functions state machine that
orchestrates, and Fargate task definitions it launches on demand. Neither exists in the estate
today, so there is nothing to adopt and no consumer sees a plan change.

`step-functions` takes a Standard state machine's definition as a JSON string plus a substitutions
map, and creates the execution role, a CloudWatch log group with retention and optional KMS, and the
logging grant the service needs. The role's work permissions are a caller-supplied statement list in
the same shape `github-actions-role` uses, because only the definition knows what its states call.
Log level and include-execution-data are toggles, X-Ray tracing is off by default and carries its own
grant when turned on. `caller_policy_json` is the other half: start, describe and stop executions,
plus the three task-token actions an activity worker needs.

Substitution is done in the module with `templatestring` rather than by the provider, because
`aws_sfn_state_machine` has no `definition_substitutions` argument despite the name appearing in
SAM and CDK.

`ecs-fargate` takes a map of tasks and creates the cluster, a task definition per entry, a log group
per task, one shared task execution role and a task role per task. Container Insights is off by
default on cost grounds and arm64 is the default architecture, which the image has to match. The
execution role's secret read grant is derived from the ARNs in the task map, picking
`secretsmanager:GetSecretValue` or `ssm:GetParameters` per ARN and truncating a Secrets Manager ARN's
json-key suffix for the policy resource while the container's `valueFrom` keeps the full reference.
`run_task_policy_json` grants `ecs:RunTask` on each family with a revision wildcard, `DescribeTasks`
and `StopTask`, and the `iam:PassRole` on both roles that `RunTask` is otherwise denied without.

There are no services, no load balancers and no scheduling: something else decides when a task runs.
Nothing in the module assumes private networking, so a task in a public subnet with a public IP and
no NAT works as-is; the network configuration belongs to the `RunTask` call.

`examples/step-functions-basic` composes the two, running the Fargate task through
`ecs:runTask.sync` and then waiting on a task token. Its policy list is a reminder that a `.sync`
integration needs `events:PutRule`, `events:PutTargets` and `events:DescribeRule` on the managed
`StepFunctionsGetEventsForECSTaskRule` on top of `ecs:RunTask`.

## 2.22.1

### `app-secrets`: a kept entry the blob does not hold yet is minted **no plan change**

With `keep = true` the module indexed the current blob by the entry's key, so an existing secret
adopting `json_generate` had to go through a `keep = false` release first or the plan failed on the
missing key. A kept entry the current version does not hold is now minted fresh, and read back on
every write after that. A brand new secret still needs `keep = false` for its first write, because
the read itself fails when no version exists.

## 2.22.0

### `app-secrets`: generated values can live inside the JSON blob

A generated value could only be a secret of its own, because `generate` and `json` were mutually
exclusive. An estate that keeps one JSON `app` secret per service had no way to add a generated key
to it without paying for a second Secrets Manager secret.

`json_generate` is a map of generated keys merged into the same blob as `json`. Each entry picks a
`format`: `password` for a random_password character string, or `bytes32-base64` for 32 raw random
bytes in standard base64, which is the shape an HKDF or HMAC key wants and which a character string
cannot provide. Both generators are ephemeral, so nothing reaches state, and a key may not appear in
both `json` and `json_generate`.

The blob is written whole, and an ephemeral generator produces a fresh value on every run, so any
write of the blob would otherwise rotate every generated key in it. That is a real hazard when the
value is a key material an application has already derived from: rotating it silently invalidates
whatever it protects. `keep = true` on an entry makes the module read the secret's current version
through an `ephemeral "aws_secretsmanager_secret_version"` and write the same value through again, so
the entry survives a `version` bump made for an unrelated key. Leave `keep` false only before the
first write, because that read fails if the secret has no version yet; rotating on purpose is
`keep = false` plus a `version` bump in the same change.

The random provider floor moves to `>= 3.9`, where the ephemeral `random_bytes` landed. The ephemeral
`random_password` that 2.21.0 relies on arrived in 3.7, so a consumer sitting on 3.7 or 3.8 has to
move. A lockfile pinning random below 3.9 does not re-resolve on its own: the run stalls in init
instead of reporting a constraint it cannot satisfy, which reads as a hang rather than an error. Run
`terraform init -upgrade` and commit the refreshed `.terraform.lock.hcl` alongside the module pin.

**no plan change** for a consumer that sets no `json_generate`, once the lockfile carries random 3.9
or newer.

## 2.21.0

### `app-secrets`: secret values are written write-only and never enter state

Every value this module managed was stored in `aws_secretsmanager_secret_version.secret_string`,
which lands in Terraform state and in plan JSON. A generated value came from a managed
`random_password`, whose `result` sits in state too, so the README's claim that it "never leaves
state" described the wrong property: the value never left state because it was permanently in it.

Values now go to `secret_string_wo`, the write-only argument, which Terraform sends to AWS and then
discards. Generated values come from an `ephemeral "random_password"` rather than a managed one, so
they exist only for the duration of the run. No secret value reaches state or plan output in any
shape, `placeholder` included.

A write-only value cannot be compared against state, so Terraform needs to be told when to write. Each
entry in `secrets` takes a new `version` counter, default `1`, passed to `secret_string_wo_version`.
Terraform writes a secret only when its counter changes. Editing a `value` or a `json` entry without
bumping `version` is an empty plan and changes nothing in AWS. Bumping it rewrites the secret, and for
a `generate` secret that means rotating it, because the ephemeral generator produces a fresh value
every run. The plain counter is deliberate: deriving the trigger from a hash of the value would put a
SHA-256 of every secret into state, which is a far weaker leak than the plaintext but still an
offline-guessable fingerprint of a low-entropy value, and it is not worth it when the caller can say
what changed.

**Add `version = 1` to every secret when adopting.** For a `value`, `json` or `placeholder` secret
this is an in-place update and not a replacement: aws provider 6.50.0 compares the value already in
state against the one being written, finds them equal and plans nothing. A `generate` secret is the
exception, because the ephemeral generator cannot reproduce what state holds, so its version is
replaced and the secret rotates on the adopting apply. Neither consuming estate uses `generate`
today, so neither rotates anything taking this.

`required_version` moves to `>= 1.11` for write-only arguments, the aws floor from `>= 5.100` to
`>= 6.50` for the fix that avoids the needless replacement on the switch, and the random floor from
`>= 3.5` to `>= 3.7` for the ephemeral resource. Every WebbPulse workspace already resolves aws
6.63.0 and random 3.8.1 or newer, so no consumer moves a provider version to take this.

## 2.20.0

### `api-alarms`: an `alarms` toggle object and account wide Lambda alarms

The module created every alarm it knew how to, so a consumer paying for observability it did not
read had no lever short of forking the module. The per domain estates made it worse: a function per
domain fed the aggregate Lambda alarms through `lambda_function_names`, one metric per function per
alarm, and each new domain added billed metrics that never paged anyone.

`alarms` is an object of booleans naming each alarm the module can create. Every key defaults to a
lean set: `api_5xx` plus two new account wide Lambda alarms, `lambda_account_errors` and
`lambda_account_throttles`, which watch `AWS/Lambda` `Errors` and `Throttles` with no dimension. That
is three billed metrics however many functions the account runs, and the alarms see a function the
Terraform does not know about. One account per environment is what makes the scope correct; two
environments sharing an account would alarm on each other. Everything else, `api_integration_latency`,
`application_errors`, `rate_limit_failed_open`, `telemetry_export_errors` and `dynamodb_throttles`,
is off until its toggle turns it on. A toggle only ever subtracts, so an alarm still needs its own
input as well: `application_errors` without `error_log_groups` creates nothing. Turning an alarm off
removes its log metric filters with it. The SNS topic and its subscriptions are never gated.

The aggregate Lambda alarms are gone with everything that fed them: `lambda_function_names`,
`lambda_aggregate_alarm`, the `lambda_aggregate_*` threshold, period and evaluation inputs, and the
nine `lambda_aggregate_*` outputs. The account wide pair takes `lambda_account_errors_*` and
`lambda_account_throttles_*` threshold, period and evaluation inputs, with the defaults the per
function alarms had, and publishes `lambda_account_errors_alarm_arn` and
`lambda_account_throttles_alarm_arn`, `null` when the toggle is off. `lambda_function_name` stays as
an optional per function pair, but it names its alarms `<name_prefix>-lambda-errors` and
`-lambda-throttles`, the same names the account wide pair uses, so setting it alongside the account
wide toggles is rejected by a variable validation.

Expect a plan with destroys on adoption. A consumer on the aggregate alarms loses every alarm and log
metric filter the lean set does not include, and gains the two account wide alarms. Both WebbPulse
production accounts took it as 39 and 9 filter deletions plus 10 and 7 alarm deletions, two creates,
nothing else; staging runs with every toggle off and keeps only the topic.

## 2.19.0

### `staging-access-gate`: the cookie signing material is published as outputs **no plan change**

The shared e2e suite drives the staging sites through a real browser, and both staging sites sit
behind this gate, so the suite has to present the same CloudFront signed cookies a browser gets from
the login Lambda. Everything it needs to mint them already exists in the module, but none of it was
an output: the test role had to rebuild the SSM parameter path from the naming convention and read
the CloudFront public key id out of the console.

Four outputs are added. `signing_key_ssm_parameter_name` and `signing_key_ssm_parameter_arn` name
the SecureString holding the RSA private key, the ARN being what a consumer writes into the
`ssm:GetParameter` statement. `signing_key_pair_id` is the CloudFront public key id that goes in the
`CloudFront-Key-Pair-Id` cookie. `cookie_domain` echoes the input back so the signed policy resource
and the cookie scope come from one value rather than two that can drift.

Neither the parameter name nor the ARN is marked sensitive, because neither is: the key itself stays
in the SecureString and is never an output. Marking them would force a consumer to launder them
through a sensitive value to build an IAM policy, and would print the resulting policy document as
redacted in every plan.

Grant the read in staging only. Nothing else changes: no inputs, no resources, no existing output, so
an existing consumer takes this with an empty plan.

## 2.18.0

### `dynamodb-tables` and `identity`: global secondary index keys move to `key_schema` **no plan change**

aws provider 6.29.0 added a nested `key_schema` block to `global_secondary_index` and deprecated the
`hash_key` and `range_key` arguments inside it. Both modules wrote the deprecated form, so every plan
that touched an indexed table logged `hash_key is deprecated. Use key_schema instead.` once per index.
The four WebbPulse workspaces raised sixteen of these between them. The top level table `hash_key` and
`range_key` are not deprecated and are untouched.

Both modules now emit one `key_schema` block for the hash key and, where the index defines one, a
second for the range key. The two forms are mutually exclusive within a single index block, so the
deprecated arguments are gone rather than set alongside.

No input changes. `global_secondary_indexes` still takes `hash_key` and `range_key` and the module
translates them, so no consumer edits a root module for this.

The provider reads an index's keys back into `hash_key` and `range_key` whichever form created it, and
suppresses the resulting diff when `key_schema` is set. Its own acceptance test for the transition
asserts a no-op plan, so an existing index is neither replaced nor updated in place. The
`required_providers` floor for both modules moves from `>= 5.100` to `>= 6.32.1`, the release that
fixed a perpetual diff when an index defined a range key through `key_schema`. The `< 7.0` ceiling is
unchanged. Every WebbPulse workspace already resolves 6.64.0, so no consumer moves provider version to
take this.

## 2.17.1

### `identity`: the users stream purge wiring is gated on a plan time known boolean

The purge resources counted off `var.users_table_stream_arn != null`. A consumer turning
`stream_view_type` on its users table in the same apply that wires the purge has a stream ARN that is
unknown at plan time, and Terraform refuses to plan an unknown count at all, with
`Invalid count argument`. WebbPulse-Portfolio staging had to split the change across two applies with
a temporary workspace variable to get past it.

A new `users_stream_enabled` bool, default `false`, is now the switch. Every count, conditional local
and validation keys off it instead of off the ARN, so the value gating the plan is one the consumer
writes literally and Terraform always knows. `users_table_stream_arn` and `identity_function_name`
are still required when it is true, now checked by preconditions on the event source mapping, which
run at apply time and so never need the ARN's value during the plan. `attach_role_policies = false`
with the stream enabled is still refused at plan time.

Every input and output is kept, and a consumer that sets neither the boolean nor the ARN sees no plan
change.

**Set `users_stream_enabled = true` to keep the purge wiring.** The default is `false`, so a consumer
that passed only `users_table_stream_arn` gets the mapping, the stream grant and the three pass
through environment variables destroyed until it adds the boolean. CarModPicker staging and Portfolio
staging are the only adopters and both are updated alongside this release; no production stack sets
the ARN yet.

## 2.17.0

### `identity`: a deleted user's identity rows are purged from the users table stream

Identity owns rows keyed by a user id across ten tables but owns no user record, so a product hard
deleting a row from its own users table left credentials, passkeys, TOTP factors and refresh tokens
behind with nothing pointing at them. Nothing failed and nothing logged; the rows simply stayed.

The `identity` module gains an optional `users_table_stream_arn`. When it is set, alongside
`identity_function_name`, the module creates an `aws_lambda_event_source_mapping` from that stream to
the identity function and grants the function's role `dynamodb:DescribeStream`, `GetRecords`,
`GetShardIterator` and `ListStreams` on the stream. The mapping filters to `REMOVE` events, reports
`ReportBatchItemFailures` so one bad record does not replay a whole batch, bisects on error and
bounds retries at ten so a poison record cannot block its shard for the full 24 hours.

`identity_environment` gains `AWS_LWA_PASS_THROUGH_PATH`, `IDENTITY_EVENTS_PATH` and
`IDENTITY_USERS_KEY_ATTRIBUTE`, but only when the stream ARN is set. One input feeds both paths, so
the path the Lambda Web Adapter posts a non-HTTP invocation to and the path the application mounts
the purge route on cannot drift apart.

This landed in `identity` rather than `lambda-function` because `identity` already owns the identity
function's role policies and its environment map, while `lambda-function` is generic and would have
gained an input only one function in the fleet could use.

The mapping `depends_on` the grant: Lambda checks the role can read the stream during
`CreateEventSourceMapping`, so without that edge a fresh apply races the policy. For the same reason
`attach_role_policies = false` and a stream ARN are refused at plan time, because a grant attached
outside the module cannot be ordered before a mapping created inside it. A consumer that owns its own
policies leaves the stream ARN null and builds the mapping from `users_stream_policy_json`.

**Requires the identity package at `0.28.0` or later.** Earlier versions mount no route at
`IDENTITY_EVENTS_PATH`, so the pass through POST 404s and the mapping retries until the records
expire. The mapping and the three variables land together, so there is no half-configured state.

**Plan change for an existing consumer:** none. `users_table_stream_arn` defaults to null, which
creates no mapping, no grant and no new environment variables.

**Plan change for a consumer opting in:** one new event source mapping, one new inline role policy,
and one in place update of the identity function's environment. The users table's stream must already
be enabled, because `CreateEventSourceMapping` resolves the ARN during the create call.

### `identity`: the refresh-tokens table carries a user index again

`refresh-tokens` was keyed by `token_hash` with a single index on `family_id`, so nothing could
enumerate the families belonging to one user. A password change or a password reset therefore could
not sign the user's other devices out: `DynamoRefreshTokenStore.revoke_all_for_user` raised, and the
session service logged `session.revoke_all_unsupported` and reported nothing revoked. Every other
device stayed signed in with the old password.

The default `refresh-tokens` table gains a second index, `user_id-family_id-index`, hashed on
`user_id` and ranged on `family_id`, projecting `KEYS_ONLY`. `token_hash` comes from the table key
and the other two from the index key, which is everything the revoking write needs, so the hot
rotation path pays for nothing it does not use.

The index name reaches the application as `IDENTITY_REFRESH_USER_INDEX`, which `identity_environment`
now carries and the new `refresh_user_index_name` output exposes on its own. Both resolve from the
configured table rather than from a constant, so a consumer that overrides `tables` without the index
gets a null output and no environment variable rather than a name pointing at nothing.

**Plan change for a consumer on the default `tables`:** one in place update of the `refresh-tokens`
table adding a global secondary index, and one in place update of the identity function's
environment. The table is not replaced and stays available throughout. DynamoDB backfills the index
asynchronously and it does not answer queries until its status is `ACTIVE`, so let the backfill
finish before deploying the package version that reads it.

**Plan change for a consumer that overrides `tables`:** none until it adds the index to its own
`refresh-tokens` entry. Until it does, sign out everywhere stays a no op for that product.

### `dynamodb-tables`: **no plan change**

A Gotchas line only, noting that a users table feeding the identity purge mapping has to set
`stream_view_type` here first and that `KEYS_ONLY` is enough.

## 2.15.1

### `http-api`: the default access log explains an authorizer denial

The default `access_log_format` carried request, response and integration fields, none of which say
anything when an authorizer refuses a request before any integration runs. A 401 logged
`integrationStatus` and `integrationLatency` as `-` and nothing else, so the reason lived only in the
authorizer's own logs, and for a JWT authorizer it did not live anywhere at all.

Three fields join the default, and every existing field stays: `authorizerError`
(`$context.authorizer.error`), `errorMessage` (`$context.error.message`) and `errorType`
(`$context.error.responseType`). `authorizerError` is the first field to read for a 401 with no
integration call.

Callers that pass their own `access_log_format` are unaffected; the input still replaces the default
outright rather than merging with it.

**Plan change for a consumer that does not set `access_log_format`:** one in place update of the
stage's `access_log_settings.format`. Both consumers pin `~> 2.9`, so they pick this up on their next
run with no pin bump.

## 2.15.0

### `staging-access-gate`: log retention drops to the 7 days the estate standardised on

Seven day retention is the locked decision for this estate, and every consumer already passes 7
wherever a retention input exists: `access_log_retention_days` on both APIs, `log_retention_days` on
every domain and stream consumer Lambda, and the Transaction Search group in both repositories. The
gate was the one place the number was never passed, so its two Lambda log groups sat at the module's
own default of 14 and were the only groups in staging keeping logs twice as long as the standard.

Neither consumer sets `log_retention_days` on this module, so the default was the whole story. It is
now 7, and the input also gains the validation block its siblings in `lambda-function` and
`http-api` already carry, which rejects a number CloudWatch Logs does not accept at plan time rather
than at apply.

**Plan change for a consumer that does not set `log_retention_days`:** an in place update of
`retention_in_days` on the gate's login and authorizer log groups, from 14 to 7. Both consumers pin
`~> 2.12`, so they pick this up on their next run with no pin bump. A consumer that wants 14 can say
so explicitly.

### `staging-access-gate`: the empty audience check now reports its own error

Writing the tests turned up a validation that could never fail. The `identity_jwt.audience` check
read `length(coalesce(try(var.identity_jwt.audience, null), "")) > 0`, and `coalesce` raises when
every argument is null or an empty string. An empty audience therefore surfaced as `Call to function
"coalesce" failed: no non-null, non-empty-string arguments` rather than the message the block
carries, and no input could make the condition evaluate to `false`. It is now
`try(var.identity_jwt.audience, "") != ""`, which reports the intended error, and a test pins it.

**No plan change.** A configuration that plans today planned before.

### Every module now ships a `terraform test` suite

Five modules had tests and ten did not. All fifteen do now, so the layout section's claim that each
module directory carries "its own tests" is true rather than aspirational.

The new suites follow the existing ones: `command = plan` against a mocked provider, `override_data`
for the account and partition lookups, one long snake case `run` name per invariant, and an
`error_message` on every assertion that says why the invariant matters rather than restating the
condition. They cover the main variable branches on and off, the `validation` blocks by way of
`expect_failures`, and the outputs the two consumers actually read.

Two things worth recording, because both are easy to write and neither tests anything:

- **An output compared to the resource attribute it is defined as.** `output.role_arn ==
  aws_iam_role.this.arn` is unknown at plan time so it cannot evaluate at all, and where `outputs.tf`
  defines the output as exactly that attribute it restates the definition and would never fail. The
  suites assert plan knowable configuration instead.
- **An ordering asserted over a set.** `notification` and `subscriber` on the budget and anomaly
  resources, `subscriber_email_addresses`, and `name_servers` on `aws_route53_zone` are all sets, so
  none has an addressable index or an order to preserve. Those invariants are written as membership
  and cardinality over the set instead.

Where a value genuinely is computed, the suites supply it with `override_resource` and
`override_during = plan` and then assert the shape a consumer wires up, rather than dropping the
assertion: `invoke_arn` must be the API Gateway path form rather than the function ARN, and
`role_id` must be the plain name `aws_iam_role_policy` takes.

Two provider behaviours the suites now pin, both of which read the opposite way to the intuition:
the AWS provider folds `domain_name` into `subject_alternative_names`, so an apex plus one wildcard
reads back as two elements rather than one; and `aws_route53_zone.name_servers` is a set.

CI needed no new wiring: the discover job already builds its matrix from `modules/*/tests`. It now
also fails if any module directory has no `tests` directory, so a module cannot be added without a
suite and the coverage cannot quietly regress.

`VALIDATE_SKIP` keeps both of its entries. `acm-certificate` and `staging-dns` declare
`configuration_aliases`, and a module that does can never `terraform validate` as a root module:
validate has no test file to read, so the alias is unwired and it fails on "Provider configuration
not present". `terraform test` covers them instead, because the `.tftest.hcl` file supplies the
aliased provider itself. No `providers` mapping is needed in the `run` blocks; a top level aliased
provider block in the test file is wired up automatically.

**No plan change.** No module input, output or resource changed for the test work; the only
behavioural change in this release is the retention default above.

## 2.14.0

### `api-alarms`: telemetry export failures stop paging as application errors

`<prefix>-application-errors` fires on a single ERROR record at a zero threshold. That is right for
an application fault and wrong for the OTLP span exporter, which logs at ERROR whenever a trace
batch does not reach the X-Ray endpoint. On a Lambda sandbox teardown that is routine: the container
freezes mid-export, the POST times out or its signature has aged into a 403, and the exporter says
so at ERROR.

In Portfolio staging it was not merely noisy, it was the entire signal. Every ERROR record in
`/aws/lambda/webbpulse-staging-identity` over seven days was an export failure, 97 of them across
two loggers, and the alarm flapped continuously while no request had failed. An alarm that is always
in ALARM reports nothing.

A dropped trace is a gap in observability, not a failed request. The two now have separate alarms:

- **`error_excluded_loggers`** names the loggers whose ERROR records are pipeline failures. It
  defaults to the two OpenTelemetry exporter loggers plus `webbpulse.otel`, and it is excluded from
  the error filter pattern, which `error_filter_pattern` now builds when left at its new `null`
  default. An explicitly supplied pattern still wins outright.
- **`<prefix>-telemetry-export-errors`** is a new aggregate alarm over metric filters matching
  exactly those loggers, at `Sum > 20` over one 1 hour period with missing data not breaching. The
  threshold is a rate rather than zero because a few dropped batches an hour is the normal cost of
  an exporter in a freeze-thaw sandbox. It carries the same SNS actions, so the failure stays
  visible as "tracing is degraded" rather than "the application is erroring".
  `telemetry_alarm_enabled = false` removes it.

The two patterns are complements over one list, so a name moved out of `error_excluded_loggers`
moves its records back onto the application alarm rather than losing them.

`webbpulse.otel` is excluded alongside the library loggers because the shared package wraps the
exporter and re-logs the same failure under its own name. Its only ERROR call site is that wrapper.

One correction worth recording, because the naive form of this change silently breaks the alarm: a
JSON filter pattern's `!=` against a field the record does not carry evaluates false, so a bare
chain of `$.logger != ...` clauses stops matching any ERROR record that has no `logger` field at
all. Those records match neither the error pattern nor the telemetry one and stop alarming
entirely. The built pattern therefore carries a `$.logger NOT EXISTS` arm, and both patterns were
proved with `aws logs test-metric-filter` against real log lines before release.

Cost is one extra custom metric and one extra alarm per environment, not per function.

- New variables `error_excluded_loggers`, `telemetry_alarm_enabled`, `telemetry_alarm_threshold`,
  `telemetry_alarm_period`, `telemetry_alarm_evaluation_periods` and `telemetry_metric_name`.
- `error_filter_pattern` now defaults to `null` and builds from the exclusion list. A consumer that
  passes a literal pattern is unaffected.
- New outputs `error_filter_pattern`, `telemetry_alarm_name`, `telemetry_metric_filter_names` and
  `telemetry_metric`.
- New test suite `modules/api-alarms/tests/telemetry_error_split.tftest.hcl`.

**Plan change for any consumer passing `error_log_groups`:** every error metric filter's pattern
updates in place, and the telemetry filters and alarm are created.


## 2.12.0

### `staging-access-gate`: the authorizer no longer depends on the API it guards

Identity enforcement has never admitted a single authenticated request. Every valid RS256 token was
answered 403, with one line in the authorizer log for each:

```
WARN access token rejected: JWKS unavailable: JWKS fetch returned 403
```

The authorizer verifies a token against the issuer's JWKS, which it fetches over HTTPS. In the gate
topology the issuer is the same HTTP API the authorizer guards, and `/api/auth/.well-known/jwks.json`
carries this very authorizer like every other route. The fetch is made by the Lambda itself, so it
carries none of a browser's credentials: no gate cookie, no origin verification header. The gate
refused it, `keyFor` threw, and the token was denied. The authorizer was, in effect, asking itself
for permission to check permissions.

Nothing in the module's own tests reached it, because they stub the JWKS endpoint, and nothing in
staging verification reached it either: anonymous routes never fetch a key set at all, so a gate
checked only against anonymous traffic looks perfectly healthy. 2.11.0 bundling a PEM into the
package did not help and was never meant to. That PEM is the CloudFront signed cookie key pair,
used for RSA-SHA1 policy verification; the identity signing key is a different key entirely and
has always come from the JWKS.

Two changes, either of which closes the loop, and both are wanted:

- **The JWKS fetch presents the origin verification header.** It is the same credential the gate
  already accepts from CloudFront and from pipelines, read from the same SSM parameter the inbound
  check reads, so the authorizer presents something it already holds to a path that already accepts
  it. Nothing new is granted and the value is never logged.
- **The issuer's `.well-known` subtree is admitted anonymously.** The discovery document and the
  JWKS are public key material, published so that anyone can verify a token this issuer signed.
  They carry no user data and mutate nothing, and every other verifier of these tokens needs them
  reachable without a credential. The new `identity_anonymous_path_prefixes` input renders this,
  defaulting to `<issuer path>/.well-known/` when enforcement is on and to nothing when it is off.
  Pass `[]` for no exemption at all.

The exemption is an exact prefix on the `.well-known` subtree and nothing wider: `/api/auth/login`
and `/api/auth/.well-knownish/secrets` are still gated, which the test suite asserts alongside a
valid token accepted on an enforced route, an expired and a wrong-key token refused, and both
`.well-known` documents answering with no credential.

**Plan change:** one in-place update of the authorizer Lambda (`source_code_hash`, and the rendered
`identity_jwt_config.json` inside the archive). No other resource moves.

## 2.11.0

`staging-access-gate`: the enforced route key list and the signing public key PEM move out of the
Lambda environment, which Lambda caps at 4096 bytes, and into a rendered `identity_jwt_config.json`
inside the deployment package. CI gains a `node-tests` job. One in-place update of the authorizer
function.

## 2.10.0

`identity`: new `attach_role_policies` bool, default true, that the three role policy resources
count off, so an unknown `identity_role_name` no longer breaks the plan with `Invalid count
argument`. No plan change for a consumer already passing a role name.

## 2.9.1

`staging-access-gate`: the authorizer function description now fits Lambda's 256 character limit,
which 2.9.0 could exceed with `identity_jwt` enabled. One in-place description update.

## 2.9.0

`http-api` and `staging-access-gate`: identity access tokens enforced at the gateway. `http-api`
gains `identity_jwt`, `identity_jwt_depends_on` and a per-route `require_identity_jwt` that puts
marked routes behind a native JWT authorizer as a second route resource; `staging-access-gate` gains
`identity_jwt` and `identity_jwt_route_keys` so its own Lambda does the same check behind the gate
cookie. Additive, no plan change for a consumer that sets neither.

## 2.8.0

`identity`: the M5 passkey tables (`passkeys` with a `credential_id-index` GSI, `webauthn-challenges`
with a TTL) and the M6 OAuth tables (`oauth-states` with a TTL, `oauth-links` with a `user_id-index`
GSI). Additive, no input or output changed.

## 2.7.0

`identity`: the M4 tables `totp-factors` and `recovery-codes`, plus an optional symmetric KMS
envelope key for the TOTP seed via `enable_mfa_encryption_key`, with rotation on and the grant
conditioned on an encryption context purpose. Adds `IDENTITY_DATA_KEY_ARN` and five `mfa_*` outputs.
Taking it adds two tables, one key, one alias and one role policy.

## 2.6.0

New module `identity`: the RSA signing keys with an ordered rotation list, the identity DynamoDB
tables with the key schemas the `webbpulse.identity` package requires, the signing and table grants,
an optional API Gateway JWT authorizer, and the `identity_environment` map. No plan change for
existing consumers.

## 2.5.1

`http-api`: `authorizer_id` now resolves to null unless the route's effective `authorization_type`
is `CUSTOM` or `JWT`, ending a perpetual in-place diff on `NONE` and `AWS_IAM` routes.

## 2.5.0

`dynamodb-tables`: new optional per-table `stream_view_type`, which enables a DynamoDB stream on
that table. No plan change for a consumer that sets nothing.

## 2.4.0

`api-alarms`: `rate_limit_fail_open_alarm` turns `rate_limit_failed_open` log records into one
metric and one alarm, for the rate limiter allowing traffic when it cannot reach its table. Off by
default, so no plan change. Check the log shape first: the default JSON pattern matches a top level
field, not a substring in the message.

## 2.3.0

`staging-access-gate`: read the region as `region` and require provider 6.x.

## 2.2.0

`api-alarms`: `lambda_function_names` no longer caps at 10. The list is split into groups of at most
10, in list order, each with its own errors and throttles alarm pair; the first group keeps the
existing unsuffixed names and later groups are numbered from 2. New plural alarm name and ARN
outputs. No plan change at 10 or fewer names. Note that `lambda_aggregate_threshold` applies within
a group, not across the estate, and that appending to the list never re-chunks an earlier group.

## 2.1.0

`api-alarms`: aggregate Lambda alarms over a function per domain. `lambda_function_names` plus
`lambda_aggregate_alarm` build one errors and one throttles metric math alarm summing every listed
function. Capped at 10 names, lifted in 2.2.0. Off by default.

## 2.0.2

Patch release.

## 2.0.1

Patch release.

## 2.0.0

`http-api`: breaking. The module takes an `integrations` map, a `routes` map and
`default_integration` instead of a single backend; per-route throttling and `cors_configuration`
were added, and the `integration_id` output was removed. `moved` blocks adopt a 1.x consumer whose
single integration is named `legacy` with zero changes.

## 1.8.0

`api-alarms`: a CloudWatch Logs metric filter alarm on the errors the application logs, through
`error_log_groups`, plus `lambda_errors_alarm_function_name`. `lambda-function`: `Image` package
type and an X-Ray write policy. New `ecr-repository` and `codeartifact` modules.

## 1.7.1

`api-alarms`: the aggregate DynamoDB throttle alarm became a single Metrics Insights query, because
PutMetricAlarm rejects an alarm holding two of them.

## 1.7.0 and earlier

See the tag messages and the GitHub releases.
