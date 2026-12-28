# terraform-aws-spa-frontend

A single-page application served from a private S3 bucket through CloudFront: the bucket, its public
access block and policy, an origin access control, the distribution, and optionally the Route 53
alias records. Client-side routes work because 403 and 404 from S3 come back as the SPA shell with a
200. With `access_gate` set, only 404 does: 403 goes to the gate's sign-in-required page instead.
With `not_found_page_path` set, 404 serves that page with a real 404 status instead of the shell.
Every S3 behavior carries a response headers policy: HSTS, nosniff, a strict referrer policy,
`X-Frame-Options: DENY`, a deny-by-default Permissions-Policy, same-origin COOP and CORP, no `Server`
header, and a Content-Security-Policy, report-only by default (see
[Security headers](#security-headers)).

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/spa-frontend`.

## Usage

```hcl
module "frontend" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/spa-frontend"
  version = "~> 1.5"

  name = "example-production-frontend"

  aliases             = ["www.example.com", "example.com"]
  acm_certificate_arn = aws_acm_certificate_validation.this.certificate_arn

  create_dns_records = true
  zone_id            = aws_route53_zone.this.zone_id
  dns_records = {
    www  = "www.example.com"
    apex = "example.com"
  }
}
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Base name; S3 bucket name and OAC name unless overridden | required |
| `bucket_name` | S3 bucket holding the built site; falls back to `name` | `null` |
| `origin_access_control_name` | OAC name; falls back to `name` | `null` |
| `bucket_policy_sid` | Sid of the CloudFront read statement in the bucket policy | `"AllowCloudFrontServicePrincipal"` |
| `origin_id` | `origin_id` of the S3 origin inside the distribution | `"s3-frontend"` |
| `aliases` | Alternate domain names; the first is canonical and drives `frontend_url` | `[]` |
| `acm_certificate_arn` | Validated us-east-1 certificate covering every alias | `null` |
| `minimum_protocol_version` | Viewer TLS floor when a custom certificate is in use | `"TLSv1.2_2021"` |
| `price_class` | CloudFront price class | `"PriceClass_100"` |
| `default_root_object` | Root object and SPA shell path | `"index.html"` |
| `ipv6_enabled` | Whether the distribution answers over IPv6 | `true` |
| `comment` | Comment shown in the CloudFront console | `null` |
| `cache_mode` | `policies` or `forwarded_values` for the S3 behaviors | `"policies"` |
| `index_cache_mode` | Cache model for the SPA shell behavior alone; null follows `cache_mode` | `null` |
| `index_cache_policies` | Policy ids for the SPA shell behavior; null reuses the default behavior's, and a null `response_headers_policy_id` member always does | `null` |
| `cache_policy_id` | Cache policy in `policies` mode; the managed CachingOptimized policy | `"658327ea-f89d-4fab-a63d-7e88639e58f6"` |
| `origin_request_policy_id` | Origin request policy in `policies` mode | `null` |
| `response_headers_policy_id` | Your own response headers policy for every S3 behavior, in both cache modes; wins over `security_headers` | `null` |
| `security_headers` | The policy this module builds when `response_headers_policy_id` is null; see [Security headers](#security-headers) | `{}` |
| `forwarded_values` | Legacy cache settings used only in `forwarded_values` mode | `{}` |
| `spa_fallback_error_codes` | Origin error codes turned into a 200 carrying the SPA shell; 403 is dropped when `access_gate` is set | `[403, 404]` |
| `not_found_page_path` | Object such as `/404.html` served with a 404 for a missing key; drops 404 from the SPA fallback and grants CloudFront `s3:ListBucket` | `null` |
| `missing_objects_return_404` | Grant CloudFront `s3:ListBucket` so a missing key is a 404 rather than a 403; see Gotchas | `false` |
| `error_caching_min_ttl` | Seconds the fallback response, and the `not_found_page_path` response, is cached | `0` |
| `viewer_request_function_arn` | Existing CloudFront Function for the default behavior | `null` |
| `viewer_request_function` | Build the viewer-request function here from a `canonical_host`; see Gotchas | `null` |
| `access_gate` | staging-access-gate outputs; wires the gate into this distribution | `null` |
| `access_gate_origin_verify_header_value` | Deprecated and ignored since 2.83.0; a non-null value plans with a check warning | `null` |
| `api_origin` | Serve an API same-origin under a path such as `/api/*`; see [Same-origin API](#same-origin-api) | `null` |
| `api_origin_custom_headers` | Sensitive headers CloudFront adds to every request to `api_origin`, such as an origin verification secret | `{}` |
| `public_paths` | Path patterns served anonymously past the access gate; see Gotchas | `[]` |
| `create_dns_records` | Create alias records for `dns_records` in `zone_id` | `false` |
| `zone_id` | Route 53 hosted zone receiving the alias records | `null` |
| `dns_records` | `{ label = hostname }`; every hostname must also be in `aliases` | `{}` |
| `create_aaaa_records` | Also create AAAA alias records | `false` |
| `tags` | Tags on the bucket and the distribution | `{}` |
| `distribution_tags` | Extra tags for the distribution only, merged over `tags` | `{}` |

`forwarded_values` and `access_gate` object shapes:

```hcl
forwarded_values = {
  query_string    = optional(bool, false)
  cookies_forward = optional(string, "none")
  headers         = optional(list(string))
  min_ttl         = optional(number, 0)
  default_ttl     = optional(number, 86400)
  max_ttl         = optional(number, 31536000)
}

access_gate = {
  key_group_id                                           = string
  viewer_request_function_arn                            = string
  login_origin_domain_name                               = string
  login_origin_access_control_id                         = string
  auth_path_pattern                                      = string
  cache_policy_id_caching_disabled                       = string
  origin_request_policy_id_all_viewer_except_host_header = string
  login_origin_id                                        = optional(string, "access-gate-login")
  session_required_path                                  = optional(string)
  sign_spa_shell                                         = optional(bool, false)
  signed_path_patterns                                   = optional(list(string), [])
  unsigned_document_routes                               = optional(bool, false)

  api_origin_domain_name    = optional(string)
  api_path_pattern          = optional(string)
  origin_verify_header_name = optional(string)
  api_origin_id             = optional(string, "api")
}
```

## Outputs

| Name | Description |
| --- | --- |
| `bucket_name` | Bucket the deploy pipeline syncs into |
| `bucket_arn` | Bucket ARN, for deploy role IAM policies |
| `bucket_regional_domain_name` | Regional bucket domain name, as used for the S3 origin |
| `distribution_id` | Distribution id, for cache invalidations |
| `distribution_arn` | Distribution ARN, for deploy role IAM policies |
| `distribution_domain_name` | The distribution's own hostname |
| `distribution_hosted_zone_id` | Hosted zone id for alias records pointing at the distribution |
| `origin_access_control_id` | Id of the origin access control |
| `origin_id` | `origin_id` of the S3 origin |
| `frontend_url` | `https://` plus the first alias, or the CloudFront hostname |
| `response_headers_policy_id` | Response headers policy on the S3 behaviors: yours, the module's, or null |
| `content_security_policy` | `{ mode, header, value }` of the CSP the module sends, or null |

### Outputs added with `viewer_request_function`

| Name | Description |
| --- | --- |
| `viewer_request_function_arn` | ARN of the viewer-request function in force on the default behavior |
| `viewer_request_handler_js` | Rendered `appHandler` JavaScript, for a gate's `viewer_request_handler_js` |

## Security headers

With `response_headers_policy_id` null, the module builds `<name>-security-headers` and attaches it
to the default behavior, every `public_paths` behavior and the SPA shell behavior, in both cache
modes. The gate's login and API behaviors keep no policy: the login Lambda and the API set their
own headers.

| Header | Value |
| --- | --- |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains`; `preload` only with `hsts_preload` |
| `X-Content-Type-Options` | `nosniff` |
| `X-Frame-Options` | `DENY` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` |
| `Content-Security-Policy-Report-Only` | the SPA baseline below plus your sources; `Content-Security-Policy` once `mode = "enforce"` |
| `Permissions-Policy` | `accelerometer=(), bluetooth=(), camera=(), display-capture=(), geolocation=(), gyroscope=(), hid=(), idle-detection=(), magnetometer=(), microphone=(), midi=(), payment=(), serial=(), usb=(), xr-spatial-tracking=()`, with `permissions_policy.features` merged over it |
| `Cross-Origin-Opener-Policy` | `same-origin`; `cross_origin_opener_policy` sets another value or `off` |
| `Cross-Origin-Resource-Policy` | `same-origin`; `cross_origin_resource_policy` sets another value or `off` |
| `Cross-Origin-Embedder-Policy` | not sent; `cross_origin_embedder_policy = "require-corp"` or `"credentialless"` opts in |
| `Server` | removed unless `remove_server_header = false` |

The baseline is `default-src 'self'; connect-src 'self'; img-src 'self' data:; script-src 'self';
style-src 'self' 'unsafe-inline'; font-src 'self' data:; object-src 'none'; base-uri 'self';
form-action 'self'; frame-ancestors 'none'`. Each list adds sources to its own directive;
`frame_src`, `media_src` and `worker_src` add that directive only when non-empty.
`style_src_unsafe_inline = false` drops `'unsafe-inline'` from `style-src`. Keep it while the
frontend renders `<style>` elements or `style` attributes in markup: the Site inlines its CSS at
prerender, Standupless renders KaTeX and Mermaid output and a boot splash `<style>`, and
CarModPicker's Radix and sonner components inject `<style>`. React's `style={...}` prop is set
through the DOM and needs no `'unsafe-inline'`.

A `permissions_policy.features` entry maps a feature to its allowlist and replaces the default for
that feature: `[]` denies it, and tokens are `self`, `*`, `src` or an https origin, which the
module quotes. `cross_origin_opener_policy = "same-origin-allow-popups"` is the value a site that
opens a cross-origin sign-in popup and reads its result through `window.opener` needs.
`cross_origin_embedder_policy` is off by default because `require-corp` blocks every cross-origin
image, font and script that sends no CORP or CORS header.

```hcl
security_headers = {
  hsts_max_age_seconds    = optional(number, 31536000)
  hsts_include_subdomains = optional(bool, true)
  hsts_preload            = optional(bool, false)
  enabled                 = optional(bool, true)
  name                    = optional(string)

  content_security_policy = optional(object({
    mode        = optional(string, "report_only")
    connect_src = optional(list(string), [])
    img_src     = optional(list(string), [])
    script_src  = optional(list(string), [])
    style_src   = optional(list(string), [])
    font_src    = optional(list(string), [])
    frame_src   = optional(list(string), [])
    media_src   = optional(list(string), [])
    worker_src  = optional(list(string), [])
    form_action = optional(list(string), [])
    report_uri  = optional(string)

    style_src_unsafe_inline = optional(bool, true)
  }), {})

  permissions_policy = optional(object({
    enabled  = optional(bool, true)
    features = optional(map(list(string)), {})
  }), {})
  cross_origin_opener_policy   = optional(string, "same-origin")
  cross_origin_resource_policy = optional(string, "same-origin")
  cross_origin_embedder_policy = optional(string, "off")
  remove_server_header         = optional(bool, true)
}
```

**Why CSP starts in report-only.** The policy arrived in 2.37, a minor release that adopters on
`~> 2.x` pick up without touching their code. An enforcing CSP that does not list a product's API
host, its inline bootstrap script or its third-party scripts blanks the page, so the default sends
`Content-Security-Policy-Report-Only`: browsers log every violation in the console (and to
`report_uri` when set) and block nothing. The other four headers are safe for a static SPA and are on
from the first apply. Once a product's console is clean on staging, set
`content_security_policy.mode = "enforce"`. A later minor will make `enforce` the default once
every adopter has done so.

### Sources each adopter needs

What the adopters load today, from their `index.html` and frontend source. An inline `<script>` in
`index.html` needs its `'sha256-...'` hash in `script_src`; the browser console prints the expected
hash in its report-only violation, and the hash changes whenever the script does. Stripe Checkout,
the Stripe billing portal and OAuth sign-in are full-page navigations and need no source.

| Adopter | Upgrade effect today | Sources to add before `enforce` |
| --- | --- | --- |
| CarModPicker | none: it passes the managed `SecurityHeadersPolicy` as `response_headers_policy_id`, which wins | `script_src`: the Consent Mode inline script hash, `https://accounts.google.com/gsi/client`, `https://pagead2.googlesyndication.com`, `https://*.googlesyndication.com`, `https://*.adtrafficquality.google`, `https://fundingchoicesmessages.google.com`. `connect_src`: the API host (`https://api.carmodpicker.com` in production, `frontend_api_base_url` per env), `https://accounts.google.com/gsi/`, `https://*.google.com`, `https://*.googlesyndication.com`, `https://*.doubleclick.net`, `https://*.adtrafficquality.google`. `frame_src`: `https://accounts.google.com/gsi/`, `https://*.doubleclick.net`, `https://*.googlesyndication.com`, `https://www.google.com`, `https://*.adtrafficquality.google`, `https://fundingchoicesmessages.google.com`. `style_src`: `https://accounts.google.com/gsi/style`. `img_src`: `https:`, because part images come from any retailer host and AdSense creatives from many. |
| Standupless | none: it passes the managed `SecurityHeadersPolicy`, which wins | `script_src`: the theme and accent inline script hash. `connect_src`: the API host (`https://api.standupless.dev`, `https://api.staging.standupless.dev`) and the uploads bucket host the presigned PUTs go to (`https://<bucket>.s3.<region>.amazonaws.com`). `img_src`: `https://avatars.githubusercontent.com` and the uploads bucket host. `media_src`: the uploads bucket host. |
| WebbPulse-Terraform | gains the module policy with CSP report-only on every S3 behavior, the shell and `/.well-known/terraform.json` included | `script_src`: the theme inline script hash. `connect_src`: the API host (`https://api.terraform.webbpulse.com`, `https://api.staging.terraform.webbpulse.com`) and the artifact bucket host the configuration upload's presigned PUT goes to. |
| Portfolio company site | gains the module policy with CSP report-only | none: no inline script and no third-party resource. Check the HSTS gotcha first, because its alias is the `webbpulse.com` apex. |
| Portfolio frontend | none while it pins `~> 1.1` | `style_src`: `https://fonts.googleapis.com`. `font_src`: `https://fonts.gstatic.com`. `connect_src`: `https://api.portfolio.webbpulse.com`. |

To move CarModPicker or Standupless onto the module policy, drop `response_headers_policy_id`. The
managed policy they use sends `X-Frame-Options: SAMEORIGIN` and `X-XSS-Protection` and no CSP; the
module's sends `DENY`, no `X-XSS-Protection` and the CSP.

## Same-origin API

`api_origin` puts an API behind the site's own host, so the browser calls `https://<site>/api/...`
with no CORS preflight and over the distribution's HTTP/2 or HTTP/3 connection. Null, the default,
plans no change.

```hcl
module "frontend" {
  viewer_request_function = {
    domain            = "example.com"
    prerendered_paths = ["/pricing", "/terms"]
  }

  api_origin = {
    domain_name = "api.example.com"
  }
}
```

- The module adds a custom origin for `domain_name`, HTTPS only with TLSv1.2, and an ordered behavior
  for `path_pattern` (default `/api/*`) ahead of every other. It allows every method, caches nothing
  (managed `CachingDisabled`), and forwards every viewer header except `Host`, every cookie and the
  query string (managed `AllViewerExceptHostHeader`). The API gets the request it would get at its
  own host. The behavior has no viewer-request function and no response headers policy, so the API's
  own headers reach the browser unchanged.
- **CloudFront custom error responses apply to the whole distribution**, so they would turn the
  API's own 403 and 404 into the SPA shell. With `api_origin` set the module renders none:
  `spa_fallback_error_codes` is ignored and `not_found_page_path` is refused. SPA routes are resolved
  by the viewer-request function instead. With `viewer_request_function.prerendered_paths` set, a
  listed route is rewritten to `<route>/index.html` and every other extensionless path to
  `/index.html`. Paths with an extension and `/.well-known/` pass through. CloudFront gets
  `s3:ListBucket`, so a missing asset is a plain 404. `prerendered_paths` is required when the module
  builds the function. A `viewer_request_function_arn`, or a gate `viewer_request_handler_js`, must
  rewrite routes to the shell itself.
- With `access_gate`, the API behavior carries neither `trusted_key_groups` nor the gate function.
  Attach the gate's authorizer to the API (`http_api_attached`): it checks the forwarded session
  cookie as it does on a direct call. The `access_gate` `api_*` proxy members are refused alongside
  `api_origin`.
- **With `access_gate`, the default behavior is unsigned** (staging gates only). CloudFront verifies
  the signed cookie before the viewer-request function runs, so a signed default behavior needs the
  gate's 403 sign-in page, and that page would replace the API's own 403s. Instead the module renders
  no 403 page, drops `trusted_key_groups` from the default behavior and relies on the gate function,
  which must come from a gate built with `unsigned_document_routes = true`. That function redirects a
  viewer without a live session to login, refuses a session from another signing key, answers 403 to
  any non-HTML or percent-encoded path, before and after its handler rewrites it, and only returns to a same-origin relative path after login.
  `access_gate.signed_path_patterns` is required: list every non-HTML object the site serves, such
  as `["/assets/*", "*.png", "/site.webmanifest"]`. Each becomes an ordered behavior after every
  other, with `trusted_key_groups` and no function, so the bundle is still signature-checked. Anything
  that must answer anonymously, such as `/.well-known/*`, goes in `public_paths`. A forged but
  well-formed cookie can reach the HTML documents, never the bundle or the API, and the module-built
  response headers policy adds `X-Robots-Tag: noindex, nofollow`. `sign_spa_shell` and a caller-owned
  `response_headers_policy_id` are refused in this shape.
- `read_timeout` defaults to 30 seconds, which covers API Gateway's 29 second integration limit.
  Values above 60 need an AWS quota increase and are refused.
- The API sees CloudFront's address as the connection's source IP. Rate limits and audit logs keyed
  on the source IP must read the viewer address CloudFront forwards in `X-Forwarded-For`, and only
  trust it when an origin verification header from `api_origin_custom_headers` matches.
- Cookies the API sets are scoped to the host that served the response. A host-only cookie set
  through `/api/*` lands on the site's host, not the API host, so clients that also call the API host
  directly do not share it.

## Gotchas

- **Upgrading to 2.37 plans a new `aws_cloudfront_response_headers_policy` and an in-place update of
  the distribution** for any consumer that leaves `response_headers_policy_id` null. Before 2.37 a
  `forwarded_values` consumer got no policy even when it set one, and a `policies` consumer got none
  unless it set one. `security_headers = { enabled = false }` restores the old plan exactly.
- **`hsts_include_subdomains` defaults to true, so a site on an apex alias such as `webbpulse.com`
  tells browsers to use HTTPS for every subdomain of it for a year.** Make sure every host under the
  apex answers HTTPS before the first apply, or set it to false. `hsts_preload` is off and needs an
  explicit opt-in, because leaving the preload list takes months.
- `index_cache_policies` with a null `response_headers_policy_id` member falls back to the policy
  the other S3 behaviors carry; before 2.37 it meant no policy on the shell. The shell is the one
  document the CSP and `frame-ancestors` protect, so it is never left out.
- With `access_gate` set, the gate's sign-in-required page is a 403 custom error response on the
  signed default behavior, so CloudFront may send it with this module's headers. Its inline script
  only adds `next` to the sign-in link and redirects; under an enforcing CSP without that script's
  hash the page stays put and the viewer clicks "Sign in" instead. Report-only changes nothing.
  The login, callback and logout pages travel on the auth behavior, which carries no policy.
- A CSP over 1783 characters is refused by CloudFront; the module checks the length at plan time.
  Use a wildcard host such as `https://*.googlesyndication.com` to shorten a long list.
- SPA `index.html` must not be cached like the hashed bundles; verify a cache-control flip from the
  CloudFront access log, not from the bundle name. This module does not write objects, so the
  header comes from the deploy pipeline's sync.
- `access_gate` is the module's biggest footgun: one object silently adds the login origin, the auth
  ordered behavior, an unsigned SPA shell behavior, `trusted_key_groups` on the default behavior and
  the gate's viewer-request function on every behavior. It also maps 403 to the gate's
  sign-in-required page, drops 403 from the SPA fallback and grants CloudFront `s3:ListBucket`.
- **With `access_gate` set, 403 never becomes the SPA shell.** CloudFront checks the signed cookies
  before the viewer-request function runs, so on the signed default behavior a request without a
  session is a CloudFront 403 the function never sees. When 403 fell back to the shell, a deep link
  such as `/workspaces` got a 200 shell whose `/assets/*.js` also came back as HTML, and the browser
  showed a blank page with no redirect. The 403 now serves `session_required_path` (by default
  `<auth prefix>session-required`) from the login origin with a 403; that page sends the browser to
  `<auth prefix>login?next=<the refused path and query>`. The bucket policy gains an
  `s3:ListBucket` statement so a missing key is a 404, which still falls back to the shell for a
  signed-in viewer. Without it a signed-in deep link would be a 403 too and bounce through login.
  A consumer that passes `spa_fallback_error_codes` with a gate must keep 404 in it.
- **The unsigned SPA shell trusts any well-formed cookie.** CloudFront verifies the session
  signature only on behaviors with `trusted_key_groups`. On the unsigned `/index.html` behavior the
  gate function decides, and a CloudFront Function cannot verify an RSA signature, so it only reads
  the expiry in `CloudFront-Policy`: a forged set of the three cookies with a future expiry gets the
  shell. Only the shell: its bundle sits on the signed default behavior and the API checks the
  signature itself. `access_gate.sign_spa_shell = true` closes this by putting the gate's key group
  on the shell behavior too. The cost is that an anonymous `/` or `/index.html` becomes a CloudFront
  403 that serves the sign-in-required page, whose script sends the viewer to login, instead of a
  direct 302, and the 404 fallback to the shell is then fetched through a signed behavior. It is off
  by default so `~> 2.x` adopters plan no change; turn it on in staging first and check that `/`
  reaches login and that a signed-in deep link still gets the shell.
- **`not_found_page_path` is for prerendered sites only.** With it set, a missing key is a 404 that
  serves the page with a 404 status, so search engines stop indexing soft-404s. A client-side route
  with no object behind it gets that page too, so set it only when every route is an object in the
  bucket. 403 is untouched: it still falls back to the shell, or goes to the sign-in-required page
  with `access_gate`. The `s3:ListBucket` statement is the one `access_gate` already adds, so with
  both set the policy carries it once; with a gate and this input nothing falls back to the shell.
  Null, the default, plans no change.
- **`missing_objects_return_404` changes the status S3 answers, not the fallback.** It adds the
  same `s3:ListBucket` statement `access_gate` and `not_found_page_path` add, scoped by
  `AWS:SourceArn` to this distribution, so a missing key reaches CloudFront as a 404 instead of a
  403. A 404 still listed in `spa_fallback_error_codes` becomes the shell with a 200, so a
  distribution that serves documents, such as a status page's `pages/<id>/status.json`, also sets
  `spa_fallback_error_codes = []` to let the 404 through. False, the default, plans no change.
- **`public_paths` takes named S3 paths out from behind the gate.** Each pattern becomes an ordered
  behavior ahead of the gate's own, on the S3 origin with the default behavior's cache settings,
  no `trusted_key_groups` and no viewer-request function. A viewer-request exemption cannot do
  this, because CloudFront refuses an unsigned request on a signed behavior before the function
  runs. Use it for documents a machine fetches with no session, such as a Terraform registry's
  `/.well-known/terraform.json`. Without a gate the default behavior already serves them, so
  nothing is rendered and a production distribution plans no change. A missing object is still a
  404 that falls back to the SPA shell.
- `api_origin_domain_name`, `api_path_pattern` and `origin_verify_header_name` go together. Set all
  three for proxy mode or none of them, otherwise the plan fails validation.
- Since 2.83.0 proxy mode sends no origin verification header, so no secret is in this module's
  state. The API behavior requires the gate's signed cookie and forwards it, and the gate's
  authorizer admits the request on that cookie. `access_gate_origin_verify_header_value` is ignored
  and removed in a later release.
- With `access_gate` set, `viewer_request_function_arn` is ignored: the gate's function takes the
  slot and must wrap the consumer's handler.
- `acm_certificate_arn` must be in us-east-1 and is required whenever `aliases` is non-empty.
  CloudFront accepts certificates from no other region.
- Do not feed `distribution_arn` back into the gate's `cloudfront_distribution_arn` in the same
  stack; that is a dependency cycle.
- Alias records use this module's own `aws` provider. When the zone lives in another account, leave
  `create_dns_records` false and point records at `distribution_domain_name` and
  `distribution_hosted_zone_id`.
- Every hostname in `dns_records` must also appear in `aliases`, otherwise CloudFront answers it
  with a 403. `dns_records` is keyed by label, not hostname, so addresses stay stable across
  environments.
- `ipv6_enabled` alone does not create AAAA records; `create_aaaa_records` must also be true.
- A live distribution that mixes the two cache models, `forwarded_values` on the default behavior and
  a policy-driven SPA shell behavior, plans an update on that one behavior until `index_cache_mode`
  and `index_cache_policies` match what the console shows.
- **`viewer_request_function` builds the function here instead of taking one by ARN.** It renders
  the same two templates every product had copied into its own `cloudfront_functions/` directory:
  a canonical host 301 redirect followed by the SPA URI rewrite. `canonical_host = "apex"`
  redirects `www.<domain>` to `<domain>`, `"www"` redirects the other way, and `"none"` writes no
  redirect at all and leaves only the rewrite. `domain` is the registrable domain with no `www.`
  prefix either way; the module refuses one, because `canonical_host` is what picks the side.
- **The canonical host redirect is cached for five minutes.** The 301 sends
  `Cache-Control: max-age=300`, because a browser may keep a 301 without one indefinitely.
- **Set `redirect_marker` when switching `canonical_host` on a live site.** A returning browser may
  still hold the old redirect in the other direction and loop between the two hosts. With
  `redirect_marker = "from_www"` the redirect becomes a 302 with `Cache-Control: no-store` and
  appends `from_www=1` to the query, so it lands on a URL the old redirect does not match. The
  application can strip the parameter. It cannot help a browser that has both directions cached,
  since that browser never sends the request.
- **`/.well-known/` is never rewritten.** The function returns any path under `/.well-known/`
  unchanged, so an extensionless document such as `/.well-known/apple-app-site-association` is
  served from S3 instead of falling into the SPA shell. Apple fetches that file without following
  redirects, so it must live on the canonical host: a request to the other host still gets the
  301. Upload it with `Content-Type: application/json`; `spa-deploy.yml@v3` from v3.25.0 does
  that for `.well-known/apple-app-site-association` in the build output. No SPA route may live
  under `/.well-known/`.
- `viewer_request_function` and `viewer_request_function_arn` are mutually exclusive and the module
  refuses both, as a `precondition` on the function. Leaving `viewer_request_function` null keeps
  the existing input working exactly as before, and an existing consumer's plan is empty.
- With `access_gate` set, the module still renders `viewer_request_handler_js` but builds no
  function of its own: the gate's function wraps the handler and takes the viewer-request slot.
  Pass the output into the gate's `viewer_request_handler_js` and the two stay in step.
- **A product adopting `viewer_request_function` from its own copy will see a one line function code
  diff, not an empty plan.** The redirect and rewrite logic is byte-identical to what CarModPicker
  and Standupless deploy today, but the comments in the shared template are worded once for both
  directions rather than per product, and `code` is a tracked attribute of
  `aws_cloudfront_function`. The apply republishes the function with identical behaviour. Adopt it
  in its own commit so that diff is readable, and add:

  ```hcl
  moved {
    from = aws_cloudfront_function.frontend_uri_rewrite
    to   = module.frontend.aws_cloudfront_function.viewer_request[0]
  }
  ```

  The `[0]` is the module's `count`. Delete the product's `cloudfront_function.tf` and its
  `cloudfront_functions/` directory in the same commit. The function's `name` defaults to
  `<name>-uri-rewrite`, which for a module named `<prefix>-frontend` is the
  `<prefix>-frontend-uri-rewrite` both products already use; `name` is immutable on a CloudFront
  Function, so a product whose existing function is called something else passes
  `viewer_request_function.name` or the `moved` block turns into a replacement.
