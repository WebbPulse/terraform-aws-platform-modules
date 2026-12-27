# terraform-aws-http-api

An API Gateway HTTP API in front of one or many Lambda functions: the API, a `$default` stage with
layered throttling and a JSON access log, one proxy integration and one invoke permission per
backend, the routes, and optionally a custom domain, API mapping, Route 53 alias and a JWT
authorizer.

The default access log line carries request, response and integration fields, plus `authorizerError`,
`errorMessage` and `errorType` so an authorizer or gateway rejection explains itself.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api`.

## Usage

```hcl
module "api" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api"
  version = "~> 2.0"

  name = "example-production-api"

  integrations = {
    legacy = {
      lambda_function_name = aws_lambda_function.api.function_name
      lambda_invoke_arn    = aws_lambda_function.api.invoke_arn
    }
  }

  default_integration = "legacy"

  domain_name     = "api.example.com"
  certificate_arn = aws_acm_certificate_validation.api.certificate_arn
  zone_id         = aws_route53_zone.this.zone_id
}
```

## Per-route throttles

The stage default applies to every route without an override, so one caller on one route can use
up the limit the whole API shares. Give the bursty routes their own caps in `route_settings` and
raise the stage default for everything else. Each capped route needs an explicit `routes` entry;
traffic that falls through to `$default` shares the `$default` limit.

```hcl
throttling_rate_limit  = 500
throttling_burst_limit = 1000

route_settings = {
  "POST /api/github/webhooks" = { throttling_rate_limit = 20, throttling_burst_limit = 40 }
  "ANY /api/mcp"              = { throttling_rate_limit = 50 }
}
```

A field left out of an entry inherits the stage value, so `ANY /api/mcp` above keeps a burst of
1000.

## Admitting agent API keys

Products issue agent keys with their own prefix, for example `wpk_`, and verify them in process.
Those bearers are not JWTs, so the native authorizer 401s them at the gateway. Switch the marked
routes to this module's Lambda authorizer to let them through:

```hcl
identity_jwt = {
  issuer   = "https://api.example.com/api/auth"
  audience = "example-production-api"

  mode             = "lambda"
  api_key_prefixes = ["wpk_"]
}
```

Nothing else changes. The routes already marked `require_identity_jwt` keep their marking, the
authorizer invoke permission is created by this module, and the backend sees the same
`authorizer.jwt.claims` for a token as it did under native mode. A bearer starting with a listed
prefix arrives with no claims, which is the backend's signal to verify the key itself.

## Per-route authorizers and cached Lambda authorizers

Lambda mode puts every marked route behind one uncached function call, including routes no agent
key ever reaches. To keep those native, leave `identity_jwt` in native mode, declare a named
Lambda authorizer backed by the same identity function, and point only the routes that carry API
keys at it:

```hcl
identity_jwt = {
  issuer              = "https://api.example.com/api/auth"
  audience            = "example-production-api"
  api_key_prefixes    = ["wpk_"]
  signing_public_keys = module.identity.signing_public_keys_pem
}

lambda_authorizers = {
  api_key = {
    identity           = true
    result_ttl_seconds = 300
    identity_sources   = ["$request.header.Authorization"]
  }
}

routes = {
  "GET /api/auth/sessions" = { integration = "identity", require_identity_jwt = true }
  "ANY /api/v1/{proxy+}"   = { integration = "api", require_identity_jwt = true, authorizer = "api_key" }
  "GET /api/health"        = { integration = "api", authorizer = "NONE" }
}
```

`GET /api/auth/sessions` stays on the native JWT authorizer. `ANY /api/v1/{proxy+}` runs the
identity function, which admits a valid token or a `wpk_` bearer, and API Gateway caches each
decision for 300 seconds per distinct `Authorization` header, so a busy agent pays one invocation
per key per five minutes instead of one per request. A route's `authorizer` is `"NONE"`,
`"identity_jwt"`, or a `lambda_authorizers` key; null keeps the existing rules. A marked route keeps
its Terraform address when it selects a named authorizer, so moving it is an in-place update.
`identity_jwt_route_keys` still lists every `require_identity_jwt` route, whatever it selects, so
the staging wiring is unchanged.

`lambda_authorizers` entries can also front a function of your own with `lambda_function_name` and
`lambda_invoke_arn`. `result_ttl_seconds` defaults to 0, the uncached path, and caching needs
`identity_sources`.

## Switching `identity_jwt` on without replacing routes

By default a `require_identity_jwt` route lives at `aws_apigatewayv2_route.this[<key>]` while
`identity_jwt` is null and at `aws_apigatewayv2_route.identity_jwt[<key>]` once it is set, so the
switch destroys and recreates it. The destroys run first: if the authorizer then fails to create, for
example because the issuer's discovery URL is not live yet, the protected routes stay deleted.

Set `stable_identity_jwt_route_addresses = true` in every environment and add one `moved` block per
marked route key to the root module that calls this one:

```hcl
module "http_api" {
  source = "..."

  stable_identity_jwt_route_addresses = true

  routes = {
    "GET /api/auth/me"     = { integration = "identity", require_identity_jwt = true }
    "ANY /api/v1/{proxy+}" = { integration = "api", require_identity_jwt = true }
  }
}

moved {
  from = module.http_api.aws_apigatewayv2_route.this["GET /api/auth/me"]
  to   = module.http_api.aws_apigatewayv2_route.identity_jwt["GET /api/auth/me"]
}

moved {
  from = module.http_api.aws_apigatewayv2_route.this["ANY /api/v1/{proxy+}"]
  to   = module.http_api.aws_apigatewayv2_route.identity_jwt["ANY /api/v1/{proxy+}"]
}
```

That apply only moves state: the routes keep the authorization they had, the access gate's `CUSTOM`
authorizer or `NONE`. The same blocks are valid whether or not `identity_jwt` is set, so staging and
production can share one configuration. Setting `identity_jwt` afterwards creates the authorizer, then
updates the routes in place. If the authorizer fails to create, the routes stay up with their previous
authorization, which is `NONE` on an API with no `authorizer_id`.

Setting `identity_jwt` back to null also keeps the route addresses, but Terraform then deletes the
authorizer before it updates the routes that used it. Treat that as a change to rehearse: API Gateway
may refuse the delete while a route still names the authorizer, and on an API with no `authorizer_id`
the routes end at `NONE`.

Without the input, the blocks fail with `Moved object still exists` wherever `identity_jwt` is null.
Without the blocks, turning the input on replaces the marked routes of an existing API once. A new
API needs no blocks. A route that selects `authorizer = "identity_jwt"` without
`require_identity_jwt` is not covered, because that selection is only valid while `identity_jwt` is
set.

## Moving routes onto a new integration

One apply can move routes from one integration to another and remove the old one, for example
consolidating several Lambda backends into one monolith. The integrations and their invoke
permissions are `create_before_destroy`, and every route waits on the permissions, so the apply
runs in this order: create the new integration and its permission, retarget the routes, then
delete the old permissions and integrations. No route is ever left on an integration that has lost
its permission, and the old integration is never deleted while a route still names it, which API
Gateway refuses with `409 ConflictException ... referenced by the following Routes`.

The route-to-permission ordering is read from the dependencies Terraform records in state, which
only an apply on 2.84.0 or later writes; the bump's own apply writes them even when it changes no
resource. Take the module bump in an apply of its own before the first move after upgrading. Folded into the bump, the move still never hits the 409, but an old
permission can be deleted a few seconds before its routes retarget.

A new permission is created before the one it replaces is deleted, so the two must not share a
`statement_id` on the same function and qualifier, or the create fails with
`ResourceConflictException`. Renaming the default integration's key while keeping its function is
the usual way to hit it, since both keys resolve to `lambda_permission_statement_id`. Set the new
entry's own `lambda_permission_statement_id` to a different value for that move. The failure is
safe: the routes wait on the permission, so nothing has moved when it fails.

## Granting the e2e suite its reads

The shared `webbpulse.e2e` suite reads the live routes and authorizers with `apigateway:GET` and
finds each probe's access log entry with `logs:FilterLogEvents`. `e2e_reader_policy_statements`
carries both grants in the `github-actions-role` `policy_statements` shape, so concat it into
whichever role runs the suite instead of building the ARNs by hand:

```hcl
module "github_actions_role" {
  source = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/github-actions-role"

  policy_statements = concat(
    local.deploy_statements,
    module.api.e2e_reader_policy_statements,
  )
}
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | API name, and the default access log group name `/aws/apigateway/<name>` | required |
| `integrations` | Lambda backends keyed by a short stable name, one integration and one invoke permission each | required |
| `description` | API description shown in the console, null for none | `null` |
| `default_integration` | Which `integrations` key serves `$default`; null creates no `$default` route | `"legacy"` |
| `routes` | Explicit routes keyed by route key, each naming an integration and its authorization | `{}` |
| `payload_format_version` | Default proxy payload format for integrations that set none, `1.0` or `2.0` | `"2.0"` |
| `throttling_burst_limit` | Stage default route burst limit | `50` |
| `throttling_rate_limit` | Stage default route requests per second | `25` |
| `route_settings` | Per-route throttle and metrics overrides keyed by route key or `"$default"`; omitted fields inherit the stage value | `{}` |
| `detailed_metrics_enabled` | Per-route CloudWatch metrics for the whole stage | `false` |
| `access_log_group_name` | Access log group name, null for `/aws/apigateway/<name>` | `null` |
| `access_log_retention_days` | Access log retention in days, 0 keeps logs forever | `14` |
| `access_log_format` | Field name to `$context` variable, stored as `jsonencode()` with sorted keys | 21 fields including the matched `routeKey` and the caller's subject, session id and auth source, never the raw path or query string, see `variables.tf`; `$context.path` is rejected |
| `lambda_permission_statement_id` | Base `statement_id` of the invoke permissions | `"AllowHttpApiInvoke"` |
| `disable_execute_api_endpoint` | Turn off the execute-api hostname; requires `domain_name` | `false` |
| `authorizer_id` | Authorizer applied to every route as `CUSTOM`, null makes every route `NONE` | `null` |
| `cors_configuration` | API-level CORS object, null creates no `cors_configuration` block | `null` |
| `domain_name` | Custom hostname, null creates no domain, mapping or DNS record | `null` |
| `certificate_arn` | Issued ACM certificate in this region, required with `domain_name` | `null` |
| `zone_id` | Route 53 zone for the alias record, same account as the API | `null` |
| `dns_record_enabled` | Plan time known override for whether the alias record is written; null derives it from `zone_id` | `null` |
| `domain_name_tags` | Extra tags on the custom domain only, merged over `tags` | `{}` |
| `tags` | Tags on the API, stage, log group and custom domain | `{}` |
| `identity_jwt` | Turns on gateway enforcement of the identity module's access tokens, `mode` picking the native or the Lambda authorizer | `null` |
| `lambda_authorizers` | Named REQUEST authorizers a route selects with its `authorizer` field, optionally cached; `identity = true` runs the identity function | `{}` |
| `stable_identity_jwt_route_addresses` | Keeps `require_identity_jwt` routes at `aws_apigatewayv2_route.identity_jwt[<key>]` while `identity_jwt` is null, so setting it later updates them in place. An existing API needs a `moved` block per marked key | `false` |
| `identity_jwt_depends_on` | Scalar attributes, such as a `lambda-api` module's `alias_arn` and `version`, that must already answer before the JWT authorizer is created. Whole module or resource values are refused | `[]` |

Object shapes:

```hcl
integrations = map(object({
  lambda_function_name           = string
  lambda_invoke_arn              = string # the invoke_arn, not the plain arn
  payload_format_version         = optional(string)
  timeout_milliseconds           = optional(number) # 50 to 30000
  lambda_permission_statement_id = optional(string)
  lambda_qualifier               = optional(string) # alias name; lambda_invoke_arn is then the alias's
}))

routes = map(object({
  integration          = string
  authorization_type   = optional(string) # NONE, CUSTOM, AWS_IAM or JWT
  authorizer_id        = optional(string)
  authorization_scopes = optional(list(string))
  require_identity_jwt = optional(bool, false)
  authorizer           = optional(string)
}))

lambda_authorizers = map(object({
  identity                = optional(bool, false)
  lambda_function_name    = optional(string)
  lambda_invoke_arn       = optional(string)
  name                    = optional(string)
  result_ttl_seconds      = optional(number, 0)
  identity_sources        = optional(list(string))
  payload_format_version  = optional(string, "2.0")
  enable_simple_responses = optional(bool, true)
}))

route_settings = map(object({
  throttling_burst_limit   = optional(number)
  throttling_rate_limit    = optional(number)
  detailed_metrics_enabled = optional(bool)
}))

cors_configuration = object({
  allow_credentials = optional(bool)
  allow_headers     = optional(list(string))
  allow_methods     = optional(list(string))
  allow_origins     = optional(list(string))
  expose_headers    = optional(list(string))
  max_age           = optional(number)
})

identity_jwt = object({
  issuer           = string # https, no trailing slash, already serving discovery
  audience         = string
  name             = optional(string) # defaults to "<name>-identity-jwt"
  audiences        = optional(list(string))
  identity_sources = optional(list(string)) # defaults to ["$request.header.Authorization"]
  authorizer_id    = optional(string)       # attach an existing authorizer instead of creating one

  # "native" is API Gateway's own JWT authorizer, "lambda" is this module's
  # REQUEST authorizer. Only "lambda" can admit an API key bearer.
  mode = optional(string, "native")

  # lambda mode only
  api_key_prefixes          = optional(list(string), [])
  result_ttl_seconds        = optional(number, 0) # lambda mode refuses anything but 0
  jwks_url                  = optional(string) # defaults to "<issuer>/.well-known/jwks.json"
  jwks_ttl_seconds          = optional(number, 300)
  jwks_fetch_timeout_ms     = optional(number, 4000)
  clock_skew_seconds        = optional(number, 60)
  signing_public_keys       = optional(list(string), []) # module.identity.signing_public_keys_pem
  lambda_function_name      = optional(string) # defaults to "<name>-identity-authorizer"
  lambda_log_retention_days = optional(number, 14)
})
```

## Outputs

| Name | Description |
| --- | --- |
| `api_id` | API id; give it to staging-access-gate as `http_api_id` |
| `api_arn` | API ARN |
| `execution_arn` | Execution ARN, the prefix of every route's invoke ARN |
| `api_endpoint` | The execute-api endpoint, which answers 403 once disabled |
| `stage_id` | `$default` stage id |
| `stage_arn` | `$default` stage ARN |
| `integration_ids` | Integration ids keyed by `integrations` key |
| `default_integration_id` | Id of the integration behind `$default`, null when there is none |
| `route_ids` | Route ids keyed by route key, `$default` included |
| `route_integrations` | Which integration serves each route key |
| `lambda_permission_statement_ids` | `statement_id` of each invoke permission, keyed by `integrations` key |
| `access_log_group_name` | Access log group name |
| `access_log_group_arn` | Access log group ARN |
| `e2e_reader_policy_statements` | `github-actions-role` `policy_statements` the shared `webbpulse.e2e` suite needs: `apigateway:GET` on the API and `/*` (sid `E2EReadGatewayRoutes`, gateway route coverage) and `logs:FilterLogEvents` on the access log group and `:*` (sid `E2EReadAccessLog`, access log checks) |
| `domain_name` | The custom hostname, null when none was configured |
| `custom_domain_target_domain_name` | Regional hostname to alias to, null when no custom domain |
| `custom_domain_hosted_zone_id` | Hosted zone id of that hostname, null when no custom domain |
| `api_url` | `https://<domain_name>`, or the execute-api endpoint without a domain |
| `identity_jwt_authorizer_id` | Id of the identity authorizer in either mode, null when `identity_jwt` is unset |
| `identity_jwt_authorizer_name` | Name of the authorizer this module created, null when one was supplied |
| `identity_jwt_mode` | `"native"` or `"lambda"`, null when `identity_jwt` is unset |
| `identity_authorizer_function_name` | Identity authorizer function name, null unless lambda mode or an identity `lambda_authorizers` entry built it |
| `identity_authorizer_function_arn` | Identity authorizer function ARN, null when the function was not built |
| `identity_authorizer_log_group_name` | Identity authorizer log group, the first place to read a 401, null when the function was not built |
| `identity_api_key_prefixes` | The bearer prefixes passed through to the backend, empty outside lambda mode |
| `identity_jwt_route_keys` | The marked route keys, sorted; pass to staging-access-gate |
| `route_identity_jwt_required` | Route key to whether it requires an identity token, the audit view |
| `lambda_authorizer_ids` | Authorizer id of each `lambda_authorizers` entry, keyed by name |
| `route_authorizers` | Route key to the authorizer it resolved to: a `lambda_authorizers` key, `"identity_jwt"`, `"NONE"`, or null where it follows `authorizer_id` |

## Gotchas

- Route keys cannot end in a slash. Apply fails with `BadRequestException` while the plan is green,
  and the gateway does not normalise a trailing slash.
- A path part cannot mix a literal with a `{var}`, for example `sitemap-{name}.xml`. Use literal
  route keys instead.
- Once routes are explicit method keys, OPTIONS preflights 404 unless `cors_configuration` is set on
  the API. Curl a preflight before declaring a route flip live.
- API Gateway CORS rejects `chrome-extension://` origins at apply time with `BadRequestException`
  while the plan is green. Extensions must fetch from the service worker with `host_permissions`
  instead.
- JWT claims arrive at `authorizer.jwt.claims` as a string map, so `exp` is a string, not a number.
- An authorizer denial logs `integrationStatus` and `integrationLatency` as `-` because no
  integration ran, and `authorizerError` names the reason, so it is the first field to read for a
  401 with no integration call.
- The access log identifies the caller from whichever authorizer ran. The native JWT authorizer
  fills `jwtSub` and `jwtSid` from `$context.authorizer.claims.*`; the shared identity Lambda
  authorizer (lambda mode and `staging-access-gate`) fills `lambdaSub`, `lambdaSid` and
  `authSource` (`bearer` or `api_key`) from flat context keys, because `$context.authorizer.<key>`
  cannot address a key with a dot such as `jwt.claims.sub`. Anything not set logs `-`, which is
  what an unauthenticated route shows. A session cookie is verified in the backend, not the
  gateway, so the gateway cannot log it as a source. No email, token or API key is ever logged.
- The Lambda Web Adapter passes the request context header as plain JSON, not base64.
- Discovery and JWKS are fetched at CreateAuthorizer time, so the issuer must be live before apply.
- Gate direct invocation of the function with an `x-origin-verify` header; the authorizer only
  protects the API route.
- A resource collection needs both `ANY /path` and `ANY /path/{proxy+}`. Neither key matches the
  other's requests, so writing one silently leaves half the traffic on `$default`.
- Both map keys are Terraform addresses. Renaming an `integrations` or `routes` key destroys and
  recreates that resource.
- `$default` is created from `default_integration`, never listed in `routes`; the module rejects a
  `"$default"` routes entry.
- A route whose effective type is `NONE` or `AWS_IAM` never carries an authorizer id. Attaching one
  anyway leaves a perpetual in-place `authorizer_id` diff on every later plan.
- Marking a route `require_identity_jwt` under `identity_jwt` moves it between two route resources,
  so the plan says replaced, not updated in place. The destroys run first, so if the authorizer
  then fails to create, the protected routes stay deleted. Set
  `stable_identity_jwt_route_addresses` first, as shown under
  [Switching `identity_jwt` on without replacing routes](#switching-identity_jwt-on-without-replacing-routes).
- `identity_jwt` with no route setting `require_identity_jwt` fails a precondition: the authorizer
  would attach to nothing.
- A `route_settings` key naming no route is rejected at plan time. API Gateway would accept it and
  apply it to nothing.
- The stage waits on the open routes, so a new route and its `route_settings` entry can land in one
  apply. A route behind the identity JWT authorizer cannot be ordered that way (its authorizer
  already waits on the stage); give it its settings in a later apply. The same holds for every
  marked route under `stable_identity_jwt_route_addresses`, even while `identity_jwt` is null.
- The AWS provider writes an omitted per-route `throttling_burst_limit` or `throttling_rate_limit`
  as 0, which throttles that route shut with 429s while the plan looks harmless. The module fills
  an omitted field from the stage value instead; an explicit 0 is still written and still blocks.
- Pass `aws_acm_certificate_validation.<name>.certificate_arn`, not the certificate's own `arn`, so
  the custom domain waits for validation.
- `zone_id` writes the alias record with the module's own `aws` provider, so the zone must be in the
  same account. Leave it null and write the record yourself otherwise.
- An API with no `integrations` is accepted only alongside no `routes` and a null
  `default_integration`. That is the bootstrap shape: a fresh account builds the API, its stage, log
  group and custom domain before any function image exists, and a later apply adds the backends and
  their routes. Any route with an empty `integrations` is still refused.
- `zone_id` is unknown at plan time whenever the hosted zone is created by the same apply, and the
  alias record's count cannot be derived from an unknown value: Terraform stops with `Invalid count
  argument` rather than deferring it. Pass `dns_record_enabled` as a literal boolean from the switch
  the consumer already knows, for example its custom domain flag, and a fresh account creates the
  zone and the record in one apply. Leave it null and the count derives from the id as before.
- Changing `lambda_permission_statement_id` replaces the permission. The new statement is created
  before the old one is deleted, so invokes never lapse.
- An alias behind an integration needs `lambda_qualifier` as well as the alias's invoke ARN. A
  permission on the unqualified function does not cover an invoke of `function:<name>:<alias>`, so
  without it every request is a 500 with `Invalid permissions on Lambda function` in the access log.
  `lambda-api` publishes the matching fields as its `http_api_integration` output.
  `lambda_qualifier` is ForceNew on the permission: setting or changing it later replaces the
  permission, creating the new grant before deleting the old one.
- The permission's `statement_id` stays stable as integrations are added. The default integration,
  or the only one, uses `lambda_permission_statement_id` itself, and the others append `-<key>`. An
  entry's own `lambda_permission_statement_id` overrides both. When moving a function from another
  configuration onto this module, pin an id that differs from the old permission's. The new grant is
  then created alongside the old one instead of colliding with it, and invokes never lapse.
- API Gateway's native JWT authorizer rejects any bearer that is not a JWT before the request reaches
  anything of ours, so an agent API key gets a 401 the backend never sees and no module input can
  change that. Admitting API keys at the gateway needs a REQUEST authorizer, which is what
  `identity_jwt.mode = "lambda"` builds. The module refuses `api_key_prefixes` in native mode rather
  than accept a setting that would silently admit nothing.
- Native and lambda mode hand the integration the same thing: `authorizer.jwt.claims` as a string
  map with the same keys, so a backend verifying in process cannot tell them apart. The one
  difference is that lambda mode also admits a bearer matching `api_key_prefixes` without claims,
  only `auth_source = api_key`, leaving the backend to verify the key as it already does. Lambda
  mode also adds the flat `sub`, `sid` and `auth_source` keys the access log reads.
- Lambda mode declares no identity source and does not cache. API Gateway answers 401 without
  invoking a REQUEST authorizer whenever a listed identity source is missing, and a CORS preflight
  never carries a token, so an `Authorization` source 401s every preflight on a protected `ANY`
  route and the browser reports it as a CORS error. The function admits `OPTIONS` itself and denies
  a missing token. API Gateway accepts no cache without an identity source, so every request pays
  one invocation; stay on native wherever API keys are not needed. Revocation is immediate at the
  edge as a result.
- The module creates the authorizer's `aws_lambda_permission` itself. A consumer does not add one.
- A cached `lambda_authorizers` entry keeps a decision for `result_ttl_seconds` per distinct value of
  its `identity_sources`, so a revoked key or an expired token is admitted until its entry expires.
  The cache holds the claims context too, which is the same for one token on every route.
- An `identity_sources` entry makes API Gateway answer 401 without invoking the function when that
  source is missing. Explicit routes are safe once `cors_configuration` is set, because API Gateway
  then answers preflights itself; `$default` still receives `OPTIONS`. A check warns when an entry
  declares identity sources and `cors_configuration` is null.
- The staging access gate's authorizer stays uncached. It admits on a signed cookie set and an origin
  header that vary per request, so no identity source keys its decision, and it admits preflights
  itself.
- `jwks_fetch_timeout_ms` must leave the authorizer time to answer: the function's timeout is 10
  seconds and a precondition rejects anything above `(10 - 4) * 1000`. The default 4000 ms allows one
  retry inside the budget.
- Without `signing_public_keys` a cold authorizer fetches the JWKS from the issuer, and a cold
  identity function behind it can outlast the 4 second fetch timeout, so the first call pays the
  timeout plus a retry (about 8 seconds) or is denied. Pass `module.identity.signing_public_keys_pem`
  and a token signed by a packaged key verifies with no fetch; any other kid still takes the JWKS.
- A packaged key stays trusted until the next apply, even after it leaves the JWKS. Removing it from
  `signing_key_arns` alone does not revoke it at the gateway, so the response to a compromised key
  is rotate, then apply.
- Flipping a product to lambda mode replaces the routes, because their `authorization_type` moves
  from `JWT` to `CUSTOM`, and destroys the native authorizer. Plan it as a route flip, in the same
  apply.
