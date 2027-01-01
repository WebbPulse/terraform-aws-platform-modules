# terraform-aws-staging-access-gate

Puts a CloudFront-fronted staging site, and the HTTP API behind it, behind a sign-in wall for a
fixed list of email addresses. Nothing about the application changes; the gate sits in front of it.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/staging-access-gate`.

## Usage

```hcl
module "gate" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/staging-access-gate"
  version = "~> 2.0"

  name             = "example-staging"
  cookie_domain    = "staging.example.com"
  site_host        = "www.staging.example.com"
  additional_hosts = ["staging.example.com"]
  allowed_emails   = var.staging_access_users

  http_api_id = aws_apigatewayv2_api.api.id

  viewer_request_handler_js = local.app_handler_js
}
```

The consuming distribution must add an origin for `login_origin_domain_name` with
`login_origin_access_control_id`, `trusted_key_groups = [key_group_id]` on the default behavior, the
viewer-request function on the default, `auth_path_pattern` and `/index.html` behaviors, an ordered
behavior for `auth_path_pattern`, an unsigned behavior for exactly `/index.html`, a 403 custom
error response serving `session_required_path` with response code 403 in place of any 403 to shell
fallback, and `s3:ListBucket` for CloudFront on the bucket. The `spa-frontend` module's
`access_gate` input does all of that. On the API,
set `disable_execute_api_endpoint = true` and `authorization_type = "CUSTOM"` with
`authorizer_id = module.gate.http_api_authorizer_id` on every route.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Resource prefix and Cognito hosted UI domain prefix, for example `carmodpicker-staging` | required |
| `cookie_domain` | Staging apex the signed cookies and policy are scoped to | required |
| `cookie_scope` | `domain` scopes the cookies and policy to every host under `cookie_domain`; `host` issues host-only cookies signed for the one host that signed in. See "Host-only cookies" | `"domain"` |
| `site_host` | Host the browser lands on after sign-in; must be under `cookie_domain` | required |
| `additional_hosts` | Other hosts on the distribution allowed to complete the Cognito flow | `[]` |
| `allowed_emails` | Who may sign in; each becomes a confirmed Cognito user with a verified email and no invitation | required |
| `session_hours` | Signed cookie lifetime in hours, 1 to 168 | `12` |
| `auth_path_prefix` | URI prefix routed to the login Lambda | `"/_auth/"` |
| `api_path_prefix` | URI prefix the viewer-request function treats as API traffic | `"/api/"` |
| `viewer_request_handler_js` | JavaScript defining `function appHandler(event)`, run before the gate check | `""` |
| `unsigned_document_routes` | Build the function for a `spa-frontend` distribution with `api_origin`, whose default behavior is unsigned: it checks the session's key pair id against this apply's key, answers 403 to non-HTML or percent-encoded paths, before and after its handler, and sanitizes the login return path. Staging only | `false` |
| `viewer_request_handlers` | Extra viewer-request functions, one per key, each with its own `handler_js` and at most one KeyValueStore in `key_value_store_arns`, for gating several distributions | `{}` |
| `cloudfront_distribution_arn` | Narrows the login function URL invoke permission to one distribution | `null` |
| `http_api_id` | HTTP API to attach the origin-verify REQUEST authorizer to | `null` |
| `http_api_attached` | Plan time known override for whether that authorizer is created; null derives it from `http_api_id` | `null` |
| `origin_verify_header_name` | Header the authorizer admits a direct (non-browser) caller on; CloudFront no longer sends it since 2.83.0 | `"x-origin-verify"` |
| `origin_verify_version` | Bump to write a fresh origin verify value; whole number, at least 1 | `1` |
| `signing_key_version` | Bump to make the keygen Lambda mint a new cookie signing key pair; ends every session | `1` |
| `invite_login_url`, `invite_email_subject`, `invite_email_message`, `invite_sms_message` | Deprecated and ignored since 2.81.0; no invitation is sent. A non-null value plans, with a check warning | `null` |
| `mfa_configuration` | Cognito MFA setting: `OFF`, `OPTIONAL` or `ON`; software token (TOTP) only, never SMS | `"OPTIONAL"` |
| `log_retention_days` | CloudWatch Logs retention for the module's Lambdas; 0 never expires | `7` |
| `identity_jwt` | Object turning on identity access token verification in the authorizer; see below | `null` |
| `identity_jwt_route_keys` | Route keys that must present a valid token; empty means the feature is off | `[]` |
| `identity_anonymous_path_prefixes` | Paths admitted with no gate credential and no token, matched as prefixes; null renders the issuer's `.well-known` subtree when enforcement is on | `null` |
| `ci_reader_parameters` | Which gate parameters `ci_reader_policy_statements` grants `ssm:GetParameter` on: `origin_verify`, `signing_key` (the private key and its key pair id), or both. Name only what the e2e suite reads. See "Wiring a CI role and `spa-frontend`" | `["origin_verify", "signing_key"]` |

```hcl
identity_jwt = {
  issuer             = string           # https, no trailing slash
  audience           = string
  jwks_url           = optional(string) # defaults to <issuer>/.well-known/jwks.json
  jwks_ttl_seconds   = optional(number) # 300
  clock_skew_seconds = optional(number) # 60
  api_key_prefixes   = optional(list(string)) # []; bearers with these prefixes pass through unverified
  jwks_fetch_timeout_ms = optional(number) # 4000; 500 to 10000, must cover a cold identity function
  signing_public_keys   = optional(list(string), []) # module.identity.signing_public_keys_pem
}
```

A bearer token on an enforced route whose value starts with one of `api_key_prefixes` is allowed
through with no claims context, only `auth_source = api_key` for the access log, for the function
behind the API to verify itself. Empty, the default, denies every bearer that is not a valid access token. A prefix may not be empty and may
not start with `ey`, which is where a JWT header begins.

## Outputs

| Name | Description |
| --- | --- |
| `key_group_id` | CloudFront key group to set as `trusted_key_groups` on every gated behavior |
| `viewer_request_function_arn` | CloudFront Function to associate as viewer-request |
| `login_origin_domain_name` | Origin domain name for the login Lambda function URL |
| `login_origin_access_control_id` | Origin access control id to set on the login origin |
| `auth_path_pattern` | Path pattern for the ordered behavior routing to the login origin |
| `api_path_pattern` | Path pattern for the ordered behavior routing to the API origin |
| `session_required_path` | Login origin path for the 403 custom error response; sends the viewer to login with `next` |
| `origin_verify_header_name` | Header name the authorizer admits a direct caller on |
| `origin_verify_header_value` | Deprecated: always null since 2.83.0; direct callers read the value from SSM at runtime |
| `origin_verify_ssm_parameter_name` | SSM parameter holding the origin verification header value |
| `origin_verify_ssm_parameter_arn` | ARN of that SSM parameter |
| `signing_key_ssm_parameter_name` | SSM parameter the keygen Lambda writes the cookie signing private key to (SecureString; the name only) |
| `signing_key_ssm_parameter_arn` | ARN of that SSM parameter, for the `ssm:GetParameter` grant |
| `signing_key_pair_id` | CloudFront public key id for the `CloudFront-Key-Pair-Id` cookie |
| `signing_key_pair_id_ssm_parameter_name` | SSM String parameter `<prefix>/signing-key-pair-id` holding that id; rewritten in the same apply that rotates the key, so e2e reads id and key together |
| `signing_key_pair_id_ssm_parameter_arn` | ARN of that parameter; `ci_reader_policy_statements` already grants `ssm:GetParameter` on it |
| `cookie_domain` | Domain the signed session cookies are scoped to with `cookie_scope = "domain"` |
| `cookie_scope` | The cookie scope in force, `domain` or `host` |
| `signed_policy_resources` | Every policy `Resource` the login Lambda signs and the authorizer accepts |
| `http_api_authorizer_id` | Id of the HTTP API REQUEST authorizer, null when `http_api_id` was not given |
| `user_pool_id` | Cognito user pool id |
| `user_pool_client_id` | Cognito app client id used by the login Lambda |
| `hosted_ui_domain` | Base URL of the Cognito hosted UI |
| `login_function_name` | Name of the login Lambda function |
| `login_log_group_name` | The login Lambda's log group, where each sign-in writes one `gate_sign_in` JSON line |
| `login_log_group_arn` | ARN of the login Lambda's log group |
| `cache_policy_id_caching_disabled` | AWS managed CachingDisabled cache policy id |
| `origin_request_policy_id_all_viewer_except_host_header` | AWS managed AllViewerExceptHostHeader policy id |
| `identity_jwt_enforced` | Whether the authorizer additionally requires an identity access token |
| `identity_jwt_route_keys` | The route keys it requires a token on, sorted; empty when nothing is enforced |
| `authorizer_function_arn` | Unqualified ARN of the authorizer Lambda, whose package carries `identity_jwt_config.json` |
| `ci_reader_policy_statements` | `github-actions-role` `policy_statements` letting a CI role read the gate parameters `ci_reader_parameters` names and the authorizer's identity route config: `ssm:GetParameter` on the origin verify parameter, the signing key and key pair id parameters, or both, `kms:Decrypt` on the `alias/aws/ssm` key via SSM only, and `lambda:GetFunction` on the unqualified authorizer ARN |
| `viewer_request_function_arns` | Map of `viewer_request_handlers` key to that key's viewer-request function ARN |
| `spa_frontend_access_gates` | Map of `viewer_request_handlers` key to a `spa_frontend_access_gate` object carrying that key's function |
| `spa_frontend_access_gate` | The object `spa-frontend`'s `access_gate` input takes |

## Wiring a CI role and `spa-frontend`

Concatenate the reader statements into the deploy role and pass the gate object straight through,
rather than restating each field. Index instance `[0]` behind the same flag that sets the gate's
`count`:

```hcl
module "staging_access_gate" {
  count = local.staging_gate_enabled ? 1 : 0

  http_api_id               = module.api.api_id
  viewer_request_handler_js = module.frontend.viewer_request_handler_js
}

module "deploy_role" {
  policy_statements = concat(
    local.deploy_statements,
    local.staging_gate_enabled ? module.staging_access_gate[0].ci_reader_policy_statements : [],
  )
}

module "frontend" {
  access_gate = local.staging_gate_enabled ? module.staging_access_gate[0].spa_frontend_access_gate : null
}
```

Do not write `one(module.staging_access_gate[*].spa_frontend_access_gate)`. A splat over a module
call depends on the whole module, every output and resource in it, while `[0].<output>` depends on
that one output. A consumer passes the gate `module.api.api_id` and
`module.frontend.viewer_request_handler_js`, and usually feeds `module.frontend.frontend_url` into
the API's CORS origins, so a splat in `module.frontend` closes the loop frontend, gate, API, frontend,
and `terraform validate` fails with `Error: Cycle`. Neither output the frontend reads depends on the
API or the frontend, so the indexed form has no cycle. The conditional keeps a disabled gate a null
`access_gate`, and an empty statement list rather than an index into zero instances. The deploy role
indexes for the same reason: a splat there is only safe while nothing the gate reads depends on the
role. `examples/staging-access-gate-consumer-wiring` is this wiring, and CI validates it.

A distribution that already names its login origin keeps it with
`merge(module.staging_access_gate[0].spa_frontend_access_gate, { login_origin_id = "..." })`,
since changing the origin id replaces the origin. The KMS grant names the key `alias/aws/ssm`
resolves to, which encrypts the gate's parameters because they name no key; it is never `*`.

Grant the deploy role only the parameters its e2e suite reads. A suite that sends the origin
verification header (`E2E_GATE_SSM_PARAMETER`) but never signs its own gate cookies sets
`ci_reader_parameters = ["origin_verify"]`; one that signs cookies
(`E2E_GATE_SIGNING_KEY_SSM_PARAMETER`) but never sends the header sets `["signing_key"]`. The
default grants both.

## Design

Sign-in is a Cognito user pool (admin-create-only, hosted UI, public client with PKCE). A login
Lambda behind a function URL starts the flow with an S256 code challenge, keeps the verifier in the
HttpOnly state cookie, exchanges the code with the verifier and the client id and no client
secret, and issues CloudFront signed cookies scoped to `cookie_domain`, which CloudFront verifies on
every key-group behavior. An HTTP API REQUEST authorizer verifies the same cookies, or the
`x-origin-verify` header a direct caller reads from SSM, so the API host cannot be called around
the gate.

The login Lambda signs the policy with RSA-SHA256 and sets a fourth cookie,
`CloudFront-Hash-Algorithm=SHA256`, with the same scope, path and lifetime as the other three.
CloudFront reads that cookie to pick the algorithm and treats its absence as SHA1, and the
authorizer does the same: no algorithm cookie verifies RSA-SHA1, `SHA256` verifies RSA-SHA256, and
any other value is refused. Cookies minted with SHA1 and no algorithm cookie, such as an older e2e
suite's, therefore keep working. The key pair, key group and viewer function do not depend on the
algorithm.

## Host-only cookies

`cookie_scope = "host"` drops the `Domain=` attribute from the four `CloudFront-*` cookies and signs
a policy for `https://<host>/*`, where `<host>` is the host that completed sign-in: `site_host` or
one of `additional_hosts`. No other host, including a separate `api.staging.*`, ever receives them.
The browser therefore reaches the API same-origin, through `spa-frontend`'s proxy mode: set
`access_gate.api_origin_domain_name` to the API host so `<site_host><api_path_prefix>*` forwards to
it, and point the frontend build at `https://<site_host>/api`. The HTTP API authorizer accepts a
policy for any host in `signed_policy_resources`, and a non-browser client still calls the API host
directly with the origin verification header. The `spa-frontend-with-access-gate-proxy` example
runs this way.

Each host keeps its own session, so a host that only redirects, such as an apex sending viewers to
`www`, needs no sign-in of its own. Switching an existing gate to `host` leaves the old
domain-scoped set in browsers until it expires; the login Lambda expires it on `cookie_domain` at
the next sign-in, since two sets on one request are refused by CloudFront. Anything minting cookies
with the signing key, such as an e2e suite, reads `cookie_scope` and `signed_policy_resources` to
mint the same shape.

## Several distributions

One gate can sign viewers in for several CloudFront distributions. Each key of
`viewer_request_handlers` gets its own viewer-request function, `<name>-access-gate-<key>`, running
that key's `handler_js` ahead of the same gate check. A handler that routes by host can read a
CloudFront KeyValueStore: list the store in `key_value_store_arns` (one per function, a CloudFront
limit), start `handler_js` with `import cf from 'cloudfront';`, and call `cf.kvs().get(...)`.
Associate `viewer_request_function_arns[<key>]` with that distribution's default, login and unsigned
fallback behaviors, or hand `spa_frontend_access_gates[<key>]` to its `spa-frontend`. Every
distribution routes `auth_path_pattern` to `login_origin_domain_name` and trusts `key_group_id`.
Leave `cloudfront_distribution_arn` null, since that narrows the login function URL to one
distribution.

The cookies stay `Domain=<cookie_domain>`, so every host must sit under `cookie_domain` and
`cookie_scope` must stay `"domain"`. A host that is not `site_host` or in `additional_hosts`, such as
`acme.status.staging.example.com` under a wildcard alias, cannot be a Cognito callback URL. Its
login request is sent to `site_host` with its full URL as `next`; sign-in completes there and the
viewer lands back on the host that asked. The `staging-access-gate-multi-distribution` example gates
a dashboard and a KeyValueStore-routed wildcard status distribution this way.

## Secrets and Terraform state

Since 2.83.0 no secret the gate uses is in Terraform state or a plan:

- The origin verify value comes from an ephemeral `random_password` and is written with the SSM
  parameter's write-only `value_wo`. `origin_verify_version` is its `value_wo_version`: bump it to
  write a fresh value. The number, never the value, is also in the authorizer Lambda's environment,
  so the same apply updates the function once the parameter is written. Lambda then starts new
  execution environments, which read the new value, and the old one stops working.
- The cookie signing key pair is minted by the keygen Lambda, `<name>-access-gate-keygen`, invoked
  through `aws_lambda_invocation`. It writes the private key straight to
  `signing_key_ssm_parameter_name` and returns only the public PEM, which feeds the CloudFront
  public key and the identity JWT config. Its role holds `ssm:PutParameter` on that one parameter
  and `kms:Encrypt` through SSM, and nothing that reads the key back. Terraform does not manage
  the parameter itself: the aws provider rewrites a write-only value on any other parameter update,
  which would clobber the Lambda's key. Bump `signing_key_version` to rotate; the public key is
  replaced create-before-destroy, and every session ends.
- The Cognito client is public, so there is no client secret.

Upgrading from 2.82.0 or earlier, the first apply rewrites the origin verify value, mints a new
signing key (every session ends) and replaces the Cognito client, so its id changes. The old values
remain in old state versions in the backend: purge them. The allow-list ledger fields live at `staging_access_gate/users`.

## Signing in for the first time

No message the gate causes ever carries a password, and no user password is ever in Terraform
state. Each address in `allowed_emails` is created with `message_action = "SUPPRESS"`, so Cognito
sends no invitation. An `aws_lambda_invocation` per user then calls the module's confirm Lambda,
`<name>-access-gate-confirm`, which generates a 64 character random password, sets it as the user's
permanent password, and returns only the username and what it did. Nobody is shown the password and
it is never logged or stored. The user is now `CONFIRMED` with a verified email. Tell the person
the site URL yourself. On first visit they:

1. Open the site; the gate sends them to the hosted UI sign-in page.
2. Choose **Forgot your password?** and enter their email address.
3. Enter the single-use code Cognito emails them and choose a password.
4. Sign in with it; the gate issues its cookies and returns them to the site.

The same steps recover a forgotten password later. Forgot-password needs a `CONFIRMED` user with a
verified email, which is why new users are confirmed rather than left in `FORCE_CHANGE_PASSWORD`.

The confirm Lambda only acts on a user in `FORCE_CHANGE_PASSWORD`; any other status is left alone,
so it never overwrites a password someone chose. Each invocation runs once, when it is created, and
again only if the user is recreated. Upgrading a gate creates one invocation per existing user, so a
user still holding a temporary password from an emailed invitation has it replaced on that apply
and then follows the steps above. Users who already set a password are unaffected.

## Gotchas

- Each successful sign-in logs one JSON line, `{"message":"session issued","event":"gate_sign_in",
  "email","host","next","ip","user_agent"}`, to `login_log_group_name`. `ip` comes from
  `CloudFront-Viewer-Address`, which the AllViewerExceptHostHeader origin request policy forwards
  and a viewer cannot forge; it is `unknown` when a behavior does not forward it. A subscription
  filter on `"gate_sign_in"` is the cheap way to alert on new devices or addresses.
- CloudFront validates the signed cookie before the viewer-request function runs, so on a signed
  behavior an unauthenticated request is a CloudFront 403 the function never sees; the function's
  302 to login only happens on the unsigned behaviors, which is how `/` and `/index.html` redirect.
- The viewer-request function cannot verify the RSA signature, only read the expiry in
  `CloudFront-Policy`, so on an unsigned behavior a forged cookie set with a future expiry passes
  it. That exposes the SPA shell alone, and the `spa-frontend` module's `access_gate.sign_spa_shell`
  puts `key_group_id` on the shell behavior so CloudFront verifies the signature there as well.
- **A 403 must never fall back to the SPA shell.** An unsigned `/index.html` does not rescue deep
  links, because the shell it serves loads a signed `/assets/*.js` that also 403s and also comes
  back as the shell, as HTML: the module script fails, React never mounts and the viewer sees a
  blank page with a 200. Map 403 to `session_required_path` on the login origin with a 403
  response code instead. That page reads the refused path and query from the address bar and
  replaces itself with `<auth prefix>login?next=<them>`, and `next` goes through the login
  Lambda's same-site check. A second bounce inside 15 seconds stops on the page with a sign-in
  link instead of looping, which is what a session CloudFront keeps refusing looks like. The
  `spa-frontend` module does all of this when `access_gate` is set.
- A refused asset gets that page as a 403, not a 302: a custom error response cannot redirect, and
  the function cannot run before the signature check. Only a document load can act on it, which is
  the case that matters; a script tag or fetch just fails, as it should without a session.
- Mapping 403 away from the shell means S3 must answer 404 for a missing key, so the bucket policy
  has to grant CloudFront `s3:ListBucket`. Without it a signed-in viewer's deep link is an S3 403,
  lands on the sign-in page and bounces through login. The unsigned `/index.html` behavior is still
  needed, for `/` and for the 404 fallback to fetch the shell.
- `cookie_domain` must be the bare staging apex, and `site_host` must equal it or be a subdomain,
  otherwise the signed cookies never reach the site. Both are enforced by validation.
- **Nested environments share cookies.** A gate at `example.com` sets its session cookies with
  `Domain=example.com`, so the browser also sends them to a gate at `staging.example.com`, next to
  that gate's own set. CloudFront answers 403 to any request that carries two sets of
  `CloudFront-*` cookies, whichever comes first, so the inner gate cannot simply skip the foreign
  set. Instead the login Lambda expires the four `CloudFront-*` names on every parent of
  `cookie_domain` at `/login` and `/callback`, but only when it sees a set that is not its own (a
  different key pair id, or a name sent twice). The viewer function treats a doubled cookie as no
  session, so the unsigned paths go to login and evict, and a refused signed path reaches it
  through the sign-in-required page. The authorizer admits a request when any policy and signature
  under its own key pair id verifies, so the API host works while both sets are present. The cost:
  signing in to the inner gate signs the browser out of the outer one, and moving back is one
  silent hosted UI round trip each way. The gate's other names need no scoping: `__gate_state` is
  host-only on the auth path, and the bounce marker is per-origin session storage.
- `mfa_configuration = "ON"` requires the software token (TOTP) factor and nothing else. The pool
  has no SMS configuration, so no SMS factor exists. A user with no authenticator gets Cognito's `MFA_SETUP` step in the hosted UI at their next
  sign-in, after any forced password change, and scans a QR code there, so switching an existing
  pool to `ON` prompts enrollment instead of locking anyone out. A session already signed into the
  CloudFront cookies is not cut short: the requirement lands when that session expires after
  `session_hours` or the user signs out. Identity tokens and API keys admitted through
  `identity_jwt` never touch the pool and are unaffected. Passkeys are not offered: they need
  managed login version 2 and choice-based sign-in, and the pool stays on password plus TOTP.
- The pool sets no invitation template. Cognito requires `{####}`, the temporary password, in any
  invitation template, so there is no invitation that can leave out the password; the module sends
  none. Removing the template is an in-place update of the pool.
- Leave `cloudfront_distribution_arn` null when the distribution that consumes these outputs is the
  one fronting the login Lambda; referencing it there is a dependency cycle.
- Setting `identity_jwt` alone enforces nothing. A route key must also appear in
  `identity_jwt_route_keys`, and `$default` is rejected because it is the anonymous catch-all.
- `identity_jwt.issuer` must be https with no trailing slash; a trailing slash builds a double-slash
  JWKS URL that fetches nothing.
- A cold identity function can take about two seconds to serve the JWKS, so `jwks_fetch_timeout_ms`
  has to cover a cold start. Set it too low and the first authorized call after the TTL expires
  aborts the fetch and fails with `authorizerError=Forbidden` on a valid token.
- Without `signing_public_keys` a cold authorizer fetches the JWKS from the issuer, and a cold
  identity function behind it can outlast the 4 second fetch timeout, so the first call pays the
  timeout plus a retry (about 8 seconds) or is denied. Pass `module.identity.signing_public_keys_pem`
  and a token signed by a packaged key verifies with no fetch; any other kid still takes the JWKS.
- A packaged key stays trusted until the next apply, even after it leaves the JWKS. Removing it from
  `signing_key_arns` alone does not revoke it at the gate, so the response to a compromised key
  is rotate, then apply.
- Only public key material belongs in `identity_anonymous_path_prefixes`. An application path there
  is a hole straight past the gate.
- A passed-through API key reaches the function with no `jwt.claims`, so only routes whose handlers
  verify the key in process, through `claims_or_api_key`, belong on an API that sets
  `api_key_prefixes`. A handler that reads `identity_subject` fails closed with a 401.
- The authorizer's identity half lives in `shared/identity-authorizer/identity.js` at the repo root,
  not in this module, and is packaged into both this authorizer and the http-api module's
  `identity_jwt.mode = "lambda"` authorizer. Token verification, JWKS caching and the API key
  prefix passthrough are therefore the same code in staging and production. Edits to it change both,
  and the node suite here is what covers it. Only the cookie, origin secret and anonymous path
  admission is this module's own.
- A route key naming no route on the API is inert rather than an error; the module is not given the
  API's route list and cannot tell a typo from a route not added yet.
- `http_api_id` is unknown at plan time whenever the API is created by the same apply, and the
  authorizer count cannot be derived from an unknown value: Terraform stops with `Invalid count
  argument` rather than deferring it. Pass `http_api_attached` as a literal boolean from the switch
  the consumer already knows, for example its staging gate flag, and a fresh account creates the API
  and attaches the gate in one apply. Leave it null and the count derives from the id as before.
- The authorizer environment must stay under Lambda's 4096 byte cap, which is only measured at apply
  time, so anything scaling with consumer configuration fails an apply on a green plan.
- The authorizer cannot cache: API Gateway keys its cache on identity sources and this one has none,
  so every request invokes it. Fine at staging traffic, not a production pattern.
- The gate answers allow or deny for the whole API. `identity_jwt_route_keys` only decides whether a
  token is demanded, never what it may do; application authorization is still the application's job.
- The signed cookies are also the API session, so `session_hours` is the longest an API client goes
  without another trip through the hosted UI. There is no refresh.
- Non-browser callers (a Chrome extension, a pipeline health check) cannot complete the hosted UI
  flow; they call the API directly with the origin-verify header read from SSM.
- If CloudFront cannot invoke the login function, `/_auth/login` answers 403 with
  `x-cache: Error from cloudfront` and CloudFront's own error body, because the sign-in-required
  page comes from the same function. Both `lambda:InvokeFunctionUrl` and `lambda:InvokeFunction` are
  required and the module grants both.
- The signing key outputs exist so the e2e suite can mint its own session cookies in staging: grant
  the test role `ssm:GetParameter` on `signing_key_ssm_parameter_arn` there and nowhere else. The
  name and the ARN are not sensitive and are not marked so; the key stays in the SecureString.
- `allowed_emails` must be non-empty and free of case-insensitive duplicates; a duplicate fails to
  create because a Cognito username is the email.
- `name` must not contain `aws` or `cognito`: Cognito rejects hosted UI domain prefixes that do.
- Pair the API with `disable_execute_api_endpoint = true`, and allow `https://<site_host>` with
  `allow_credentials = true` in its CORS configuration; a wildcard origin is not allowed with
  credentials.
