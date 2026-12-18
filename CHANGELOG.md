# Changelog

One tag covers every submodule in this repository, so this file is per release, not per module.
Each entry names the modules a release touched. The latest three releases are written out in full.
Everything older is a one line summary, and the tag message plus the GitHub release stay the
authoritative record for them.

An entry marked **no plan change** is one an existing consumer can take without reviewing a diff.

## 2.95.0

Targets 2.95.0.

### `spa-frontend`, `staging-access-gate`: let the API's 403 through on a gated `api_origin` distribution

**No plan change** for any consumer without `api_origin` (PLAT-801). In 2.93.0 a gated distribution
with `api_origin` kept the gate's distribution-wide 403 custom error response, so the API's own 403
came back as the HTML sign-in page. Dropping that page alone was not enough: CloudFront verifies the
signed cookie before the viewer-request function runs, so a deep link without a session would get a
raw CloudFront 403 instead of a login redirect.

With `api_origin` and `access_gate` both set, the distribution now renders no custom error response
at all, and its default behavior drops `trusted_key_groups` and relies on the gate function. The new
`access_gate.signed_path_patterns` (required in that shape, refused otherwise) lists the non-HTML
objects the site serves, such as `/assets/*`; each becomes an ordered behavior, after every other,
with `trusted_key_groups` and no function. The module-built response headers policy adds
`X-Robots-Tag: noindex, nofollow`, and `sign_spa_shell` and a caller-owned
`response_headers_policy_id` are refused in that shape.

The gate needs the new `unsigned_document_routes = true` for it, which spa-frontend requires and
reads from `spa_frontend_access_gate`. Its function then refuses a session whose
`CloudFront-Key-Pair-Id` is not the public key from the same apply, so a rotated key sends the
viewer to login; answers 403 to every path that contains a percent-encoding or is not an extensionless route or an
`.html` page, checked again after the application handler rewrites it, so an unverified cookie only ever reaches documents; and sends the login return path only when
it is a same-origin relative path, otherwise `/`. Left false, the default, the function renders byte
for byte as before. Staging gates only; SEC signed off on the design.

## 2.94.0

Targets 2.94.0.

### `staging-access-gate`: publish the CloudFront key pair id to SSM beside the signing key

**Plan change**: one new resource (PLAT-763). A String parameter `<ssm prefix>/signing-key-pair-id`
now holds the id of the gate's CloudFront public key, next to the `signing-private-key`
SecureString. Its value follows `aws_cloudfront_public_key.signing`, so a key rotation updates both
in the same apply. A CI job that signs CloudFront cookies, such as shared e2e signing in through the
gate, can then read the id from SSM instead of taking it from a workflow input or a Terraform output.
`ci_reader_policy_statements` adds the parameter to its `ReadGateParameters` statement. The new
outputs `signing_key_pair_id_ssm_parameter_name` and `signing_key_pair_id_ssm_parameter_arn` name it.
The public key, key group and viewer-request functions are unchanged, and no session cookie is
invalidated.

## 2.93.0

Targets 2.93.0.

### `spa-frontend`: serve an API same-origin through the distribution

**No plan change** for existing callers (PLAT-767). A new `api_origin` input, default `null`, adds
a custom origin for an API host and a first ordered behavior for `path_pattern` (default `/api/*`).
The behavior allows all methods, uses the managed CachingDisabled and AllViewerExceptHostHeader
policies, and compresses responses. A browser then reaches the API on the site's own host, with no
CORS preflight and over HTTP/2 or HTTP/3 (STUP-1122). The new `api_origin_custom_headers` input is
sensitive and adds headers such as an origin verification secret.

CloudFront error responses apply to the whole distribution and would turn the API's 403 and 404
into the SPA shell. With `api_origin` set, the module therefore renders no SPA fallback, grants
`s3:ListBucket` and refuses `not_found_page_path`. SPA routing moves into the viewer-request
function: the new `viewer_request_function.prerendered_paths` sends each listed route to
`<route>/index.html` and every other extensionless path to `/index.html`. Leaving it null renders
the function byte for byte as before.

Behind an `access_gate`, the API behavior carries no `trusted_key_groups` and no function, and the
API's gate authorizer checks the forwarded cookie. The default behavior keeps its signed cookie
check and the 403 sign-in page, because the gate function does not verify signatures. On a gated
distribution, API 403 responses keep their status but carry the sign-in page as the body.

## 2.92.0

`github-actions-role`: a new optional `repository` input renders rename-proof
`repo:OWNER@OWNER_ID/NAME@ID:<claim>` subjects, and `subjects` defaults to `[]` (PLAT-541). No plan
change for existing callers.

## 2.91.0

`stripe-billing`: `portal.plan_switching.adjustable_quantity.minimum` defaults to 1, matching what
Stripe stores, so adding a product to plan switching converges in one apply (PLAT-692, STUP-941).
No plan change for portals that already applied.

## 2.90.0

`http-api`, `staging-access-gate`: every module Lambda moves from `nodejs22.x` to `nodejs26.x`
(PLAT-694). In-place `runtime` updates only; `lambda-function` takes the runtime from its caller.

## 2.89.0

`staging-access-gate`: the login Lambda signs session cookies with RSA-SHA256 and sets
`CloudFront-Hash-Algorithm=SHA256`, and the authorizer verifies both SHA256 and SHA1 signatures
(PLAT-556). No plan change to inputs or outputs; the login and authorizer packages update in place.

## 2.88.0

`staging-access-gate`: a new `viewer_request_handlers` input, default `{}`, adds one viewer-request
function per key ahead of the same gate, so one sign-in covers several distributions, with new
`viewer_request_function_arns` and `spa_frontend_access_gates` outputs (PLAT-632, UPTM-67). No plan
change.

## 2.87.0

`staging-access-gate`: a `cookie_scope` input, default `"domain"`, can issue host-only session cookies
signed for the one host that completed sign-in (PLAT-629, SEC-57). No plan change at the default.

## 2.86.0

`stripe-billing`: a new `portal.plan_switching.adjustable_quantity` input, default
`{ enabled = false }`, is sent on every plan-switching product, and the README names an SSM
SecureString as the home of the Terraform key (PLAT-520, PLAT-431). Plan change for callers with
plan switching on.

## 2.85.0

`codeartifact`: the consumer `CodeArtifactRead` statement now lists package ARNs as well as
repository ARNs, so package-level read actions are allowed (PLAT-312). Additive plan change.

## 2.84.0

`http-api`: integrations and invoke permissions are `create_before_destroy`, so routes retarget
before an old integration is destroyed instead of failing with a 409 (PLAT-507). No plan change.
## 2.83.0

`staging-access-gate`, `tenant-foundation`, `stripe-billing`: no secret reaches Terraform state,
and the gated API is reachable only through CloudFront (PLAT-618). **Breaking**: needs Terraform
1.11 or later, and the first apply rotates the gate's secrets.

## 2.82.0

`tenant-foundation`: a new `stripe_webhook_enabled` input, default `true`, lets callers skip the
Stripe webhook parameter, reader policy and attachments; `moved` blocks keep the default a no-op
(PLAT-584). No plan change.

## 2.81.0

`staging-access-gate`: invitations never carry a password; users are created suppressed and a
confirm Lambda sets a random permanent password, so first sign-in goes through forgot-password
(PLAT-597). Pool update in place plus the confirm Lambda and its invocations.

## 2.80.0

`app-secrets`: a plan never reads a secret's value (PLAT-579). No plan change.

## 2.79.0

Code scanning findings resolved: the `staging-access-gate` Node tests match inline `<script>` and
`<style>` bodies with attributes and any case, and every other finding goes to SEC for dismissal
with its reason (PLAT-553). No plan change.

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

`ses-identity`: the configuration set no longer drifts on `delivery_options` (PLAT-225). No plan
change.

## 2.52.0

`github-actions-role`: presets move into attached managed policies (PLAT-293).

## 2.51.0

`github-actions-role`: `lambda_zip_deploy` preset (PLAT-234). No plan change.

## 2.50.0

`staging-access-gate`: ready-made CI reader statements and the `spa-frontend` gate object
(PLAT-155). No plan change.

## 2.49.0

`lambda-event-source`: per-mapping SQS visibility check; `lambda-api`: `kms_via_services` and
name-derived deploy ARNs (PLAT-157). No plan change.

## 2.48.0

`lambda-event-source`: new module; `identity`: alias targets for the users stream, and grants for
the lambda-api roles. No plan change.

## 2.47.0

`http-api`: per-route authorizers and cached Lambda authorizers; `ses-forwarder`: new module, the
SES inbound mail forwarder; CI: module pytest suites (PLAT-127). No plan change.

## 2.46.0

`lambda-api`: new module for zip monolith API functions; `http-api`: an integration can target a
Lambda alias; `ses-mail-domain`: a new module for one domain's SES mail DNS (PLAT-126). No plan
change.

## 2.45.0

`staging-access-gate`: packaged signing keys for the gate authorizer.

## 2.44.0

`http-api`, `identity`: packaged signing keys for the identity Lambda authorizer.

## 2.43.0

`http-api`: the default access log identifies the caller; `staging-access-gate`, `http-api`: flat
identity keys in the Lambda authorizer context (PLAT-73).

## 2.42.0

`spa-frontend`: `/.well-known/` passes through the viewer request function (PLAT-63).

## 2.41.0

`transaction-search`: Application Signals retention and a span sample ratio (PLAT-59). No plan
change.

## 2.40.0

`staging-access-gate`: document required MFA; `staging-access-gate`: structured sign-in log line,
log group outputs (TF-102, TF-104). No plan change.

## 2.39.0

`lambda-function`: an opt-in runtime baseline policy; `lambda-function`: event source gaps except
one bug fix; `github-actions-role`: opt-in deploy statement presets; `ses-identity`: MAIL FROM
records (PLAT-37). No plan change.

## 2.38.0

`github-actions-role`: wildcard subjects need an explicit opt-in; `staging-access-gate`: the user
pool defaults to optional TOTP MFA; `spa-frontend`, `staging-access-gate`: opt-in signature check on
the SPA shell; CI: actions pinned by commit SHA (PLAT-34). No plan change.

## 2.37.0

`spa-frontend`: a default security headers policy on every S3 behavior, CSP report-only; Docs,
examples and CI: module sources point at `terraform.webbpulse.com` (PLAT-31). No plan change.

## 2.36.0

`staging-access-gate`, `http-api`: the identity authorizer accepts a list of audiences (PLAT-14). No
plan change.

## 2.35.0

`identity`: the device authorization grant tables, opt in. No plan change.

## 2.34.0

`http-api`: per-route throttles inherit the stage default; `app-baseline`: subscribe to an existing
anomaly monitor. No plan change.

## 2.33.0

`staging-access-gate`: nested environments and configurable invite copy.

## 2.32.1

### Licence and `api-alarms` docs **no plan change**

The repository is relicensed under PolyForm Strict 1.0.0. The `api-alarms` README gains a gotcha:
mail link scanners follow the SNS unsubscribe link and drop confirmed email subscriptions, so
confirm with `--authenticate-on-unsubscribe true`.

## 2.32.0

`api-alarms`: plan time known switches for the id driven alarms; `app-secrets`: a secret with no
version no longer fails the plan. No plan change.

## 2.31.1

`http-api`: lambda mode admits CORS preflights.

## 2.31.0

`spa-frontend`: `public_paths` serves named paths past the access gate. No plan change.

## 2.30.1

`operator-config`: `values` reads an imported parameter. No plan change.

## 2.30.0

`app-secrets`: operator-owned keys in a JSON blob, opt in; `operator-config`: private non-secret
config an operator owns. No plan change.

## 2.29.0

`staging-access-gate` and `spa-frontend`: a refused deep link reaches login instead of a blank
shell.

## 2.28.0

`identity`: a target index on the share token table.

## 2.27.1

`identity`: an optional table can be named in `additional_table_grants`. No plan change.

## 2.27.0

`http-api`: a Lambda authorizer mode that admits agent API keys; `staging-access-gate`: the
authorizer is repackaged onto the shared source; `identity`: the share token table, opt in;
`identity`: the OAuth 2.1 authorization server and API key tables, both opt in;
`transaction-search`: the X-Ray Transaction Search wiring becomes a module; `ses-identity`: the
transactional SES setup becomes a module; `spa-frontend`: the viewer-request function can be built
here.

## 2.26.1

`staging-access-gate`: the authorizer covers a cold JWKS fetch.

## 2.26.0

`staging-access-gate`: API key bearers can pass through on identity JWT routes. No plan change.

## 2.25.1

`app-secrets`: a fresh account can plan a kept `json_generate` entry. No plan change.

## 2.25.0

`step-functions`: the definition is validated after substitution, so a placeholder can be a number
or a list; `ecs-fargate`: the set of task policies is derived from the task keys; `http-api` and
`staging-access-gate`: counts a fresh account can plan; `lambda-function`: DynamoDB stream event
sources. No plan change.

## 2.24.0

`lambda-function`: SQS event sources, and `sqs-queue` for the queues behind them. No plan change.

## 2.23.0

`vpc-public`: a VPC with public subnets only, for tasks that run on demand; `s3-bucket`: a general
purpose private bucket with scoped policy documents; `step-functions` and `ecs-fargate`: new modules
for on-demand orchestrated tasks. No plan change.

## 2.22.1

`app-secrets`: a kept entry the blob does not hold yet is minted. No plan change.

## 2.22.0

`app-secrets`: generated values can live inside the JSON blob. No plan change.

## 2.21.0

`app-secrets`: secret values are written write-only and never enter state.

## 2.20.0

`api-alarms`: an `alarms` toggle object and account wide Lambda alarms.

## 2.19.0

`staging-access-gate`: the cookie signing material is published as outputs. No plan change.

## 2.18.0

`dynamodb-tables` and `identity`: global secondary index keys move to `key_schema`. No plan change.

## 2.17.1

`identity`: the users stream purge wiring is gated on a plan time known boolean.

## 2.17.0

`identity`: a deleted user's identity rows are purged from the users table stream; `identity`: the
refresh-tokens table carries a user index again; `dynamodb-tables`:.

## 2.15.1

`http-api`: the default access log explains an authorizer denial.

## 2.15.0

`staging-access-gate`: log retention drops to the 7 days the estate standardised on;
`staging-access-gate`: the empty audience check now reports its own error; Every module now ships a
`terraform test` suite.

## 2.14.0

`api-alarms`: telemetry export failures stop paging as application errors.

## 2.12.0

`staging-access-gate`: the authorizer no longer depends on the API it guards.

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
