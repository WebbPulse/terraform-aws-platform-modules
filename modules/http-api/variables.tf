variable "name" {
  description = "Name of the HTTP API, for example carmodpicker-production-api. Also the default basis for the access log group name, /aws/apigateway/<name>."
  type        = string

  validation {
    condition     = length(var.name) >= 1 && length(var.name) <= 128
    error_message = "name must be between 1 and 128 characters."
  }
}

variable "description" {
  description = "Description shown on the API in the console. Leave null for none; an API that has no description today must keep null to plan clean."
  type        = string
  default     = null
}

variable "integrations" {
  description = <<-EOT
    The Lambda backends behind this API, keyed by a short stable name such as "legacy", "posts" or
    "users". Each entry creates one AWS_PROXY integration and one aws_lambda_permission, both
    addressed by that key, so adding or removing one backend never touches another.

    Per entry:
      lambda_function_name           name of the function, for the resource-based invoke permission
      lambda_invoke_arn              the function's invoke_arn, not its plain arn, or an alias's
                                     invoke_arn when lambda_qualifier is set
      lambda_qualifier               optional alias name, for example "live", when lambda_invoke_arn
                                     is that alias's invoke_arn. The invoke permission is then
                                     scoped to the alias, because a permission on the unqualified
                                     function does not cover an invoke of a qualified ARN. Null,
                                     the default, keeps the unqualified permission
      payload_format_version         optional, defaults to var.payload_format_version
      timeout_milliseconds           optional, 50 to 30000; null leaves the service default (30000)
                                     unset, which is what an integration that never set it has in state
      lambda_permission_statement_id optional. The default is var.lambda_permission_statement_id when
                                     this is the only integration or the default_integration, and
                                     "<var.lambda_permission_statement_id>-<key>" otherwise

    The key is a Terraform address. Renaming a key destroys and recreates that integration and its
    permission, so pick names you can live with.
  EOT

  type = map(object({
    lambda_function_name           = string
    lambda_invoke_arn              = string
    payload_format_version         = optional(string)
    timeout_milliseconds           = optional(number)
    lambda_permission_statement_id = optional(string)
    lambda_qualifier               = optional(string)
  }))

  validation {
    condition     = length(var.integrations) > 0 || (length(var.routes) == 0 && var.default_integration == null)
    error_message = "integrations must name at least one Lambda backend whenever the API has a route. An API with no integrations is allowed only alongside no routes and no default_integration, which is the bootstrap shape: a fresh account creates the API, its stage, its log group and its custom domain before any function image exists, then a later apply adds the backends and their routes."
  }

  validation {
    condition     = alltrue([for k, _ in var.integrations : can(regex("^[a-zA-Z0-9_-]{1,64}$", k))])
    error_message = "Every integrations key must be 1 to 64 characters of letters, digits, hyphens or underscores; it is a Terraform resource address."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      can(regex("^arn:aws[a-z-]*:apigateway:[a-z0-9-]+:lambda:path/2015-03-31/functions/arn:aws[a-z-]*:lambda:", i.lambda_invoke_arn))
    ])
    error_message = "Every integrations entry's lambda_invoke_arn must be the function's invoke_arn (arn:aws:apigateway:<region>:lambda:path/2015-03-31/functions/<function arn>/invocations), not its plain arn."
  }

  validation {
    condition     = alltrue([for k, i in var.integrations : length(i.lambda_function_name) > 0])
    error_message = "Every integrations entry needs a non-empty lambda_function_name."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      i.payload_format_version == null || contains(["1.0", "2.0"], coalesce(i.payload_format_version, "2.0"))
    ])
    error_message = "An integrations entry's payload_format_version must be 1.0 or 2.0."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      i.timeout_milliseconds == null || (coalesce(i.timeout_milliseconds, 30000) >= 50 && coalesce(i.timeout_milliseconds, 30000) <= 30000)
    ])
    error_message = "An integrations entry's timeout_milliseconds must be between 50 and 30000 when set."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      i.lambda_permission_statement_id == null || can(regex("^[a-zA-Z0-9-_]+$", coalesce(i.lambda_permission_statement_id, "x")))
    ])
    error_message = "An integrations entry's lambda_permission_statement_id may contain only letters, digits, hyphens and underscores."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      i.lambda_qualifier == null || can(regex("^[a-zA-Z0-9$_-]{1,128}$", coalesce(i.lambda_qualifier, "x")))
    ])
    error_message = "An integrations entry's lambda_qualifier must be an alias name or version of 1 to 128 letters, digits, hyphens and underscores."
  }

  validation {
    condition = alltrue([
      for k, i in var.integrations :
      i.lambda_qualifier == null || endswith(i.lambda_invoke_arn, ":${coalesce(i.lambda_qualifier, "x")}/invocations")
    ])
    error_message = "An integrations entry that sets lambda_qualifier must pass that qualifier's invoke_arn, ending in :<qualifier>/invocations. Without it the gateway invokes the unqualified function, which the qualified permission does not cover, and every request fails with a 500."
  }
}

variable "default_integration" {
  description = <<-EOT
    Key in integrations that serves the $default route: every request no other route claims. During
    a strangler migration this is the monolith, and each prefix moved off it is one more routes
    entry, so the monolith keeps answering everything not yet carved out.

    Set it to null to create no $default route at all, which makes the API answer 404 for anything
    the explicit routes do not match. Only do that once the migration is finished.
  EOT

  type    = string
  default = "legacy"

  validation {
    condition     = var.default_integration == null || can(regex("^[a-zA-Z0-9_-]{1,64}$", var.default_integration))
    error_message = "default_integration must be null or an integrations key."
  }
}

variable "routes" {
  description = <<-EOT
    Explicit routes in front of $default, keyed by route key. The key is the API Gateway route key
    ("ANY /api/v1/posts/{proxy+}", "GET /health") and is also the Terraform address of the route, so
    a route's address is stable as long as its key is.

    Per entry:
      integration        key in integrations that serves this route
      authorization_type optional override, NONE, CUSTOM, AWS_IAM or JWT. Null means the module's
                         own choice: CUSTOM when authorizer_id is set, NONE when it is not. Set it
                         to "NONE" only to deliberately punch a hole in the access gate, for example
                         a health check that has to answer without the gate's cookies
      authorizer_id      optional override, null means var.authorizer_id. Applied only when the
                         effective authorization_type is CUSTOM or JWT; a route that resolves to
                         NONE or AWS_IAM gets no authorizer id, because those types take none and
                         API Gateway stores nothing for them, which would otherwise show as a
                         perpetual in-place authorizer_id update on every later plan
      authorization_scopes optional JWT scopes, only meaningful with a JWT authorizer
      require_identity_jwt optional, false by default. True means this route requires a valid
                         identity access token on top of whatever else protects it, and the module
                         picks the mechanism from the environment it was configured for: with
                         identity_jwt set (production) the route becomes JWT against the identity
                         authorizer, and with identity_jwt null (staging) the route is untouched:
                         the key is published in the identity_jwt_route_keys output and the access
                         gate's Lambda authorizer, which already holds the route's only authorizer
                         slot, verifies the same token on it. An explicit authorization_type on the
                         same entry wins, so a route can still be forced open
      authorizer         optional per-route authorizer selection, null by default, which leaves the
                         route to the rules above. "NONE" opens the route. "identity_jwt" attaches
                         the identity authorizer var.identity_jwt describes, the native JWT one in
                         native mode, without needing require_identity_jwt. Any key of
                         var.lambda_authorizers attaches that REQUEST authorizer as CUSTOM, which is
                         how a route carrying agent API keys leaves the native JWT authorizer while
                         the browser only routes stay on it. It cannot be combined with
                         authorization_type or authorizer_id. A route that also sets
                         require_identity_jwt keeps its Terraform address, so switching it to a
                         lambda_authorizers key is an in-place update, not a replacement

    API Gateway picks the most specific match, so an explicit route always wins over $default. A
    resource collection needs both "ANY /path" and "ANY /path/{proxy+}"; neither key matches the
    other's requests.
  EOT

  type = map(object({
    integration          = string
    authorization_type   = optional(string)
    authorizer_id        = optional(string)
    authorization_scopes = optional(list(string))
    require_identity_jwt = optional(bool, false)
    authorizer           = optional(string)
  }))
  default = {}

  validation {
    condition     = !contains(keys(var.routes), "$default")
    error_message = "Do not list $default in routes; name the integration that serves it with default_integration instead, so the access gate's authorizer reaches it the same way it reaches every other route."
  }

  validation {
    condition = alltrue([
      for k, _ in var.routes :
      can(regex("^(ANY|GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS) /", k))
    ])
    error_message = "Every routes key must be <METHOD> <path> where METHOD is ANY, GET, POST, PUT, PATCH, DELETE, HEAD or OPTIONS and the path starts with /."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      r.authorization_type == null || contains(["NONE", "CUSTOM", "AWS_IAM", "JWT"], coalesce(r.authorization_type, "NONE"))
    ])
    error_message = "A routes entry's authorization_type must be NONE, CUSTOM, AWS_IAM or JWT."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      !coalesce(r.require_identity_jwt, false) || coalesce(r.authorization_type, "CUSTOM") != "NONE"
    ])
    error_message = "A routes entry cannot set require_identity_jwt = true together with authorization_type = \"NONE\": NONE takes no authorizer, so the token would not be checked."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      r.authorizer == null || contains(concat(["NONE", "identity_jwt"], keys(var.lambda_authorizers)), coalesce(r.authorizer, "NONE"))
    ])
    error_message = "A routes entry's authorizer must be \"NONE\", \"identity_jwt\" or a key of var.lambda_authorizers."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      r.authorizer == null || (r.authorization_type == null && r.authorizer_id == null)
    ])
    error_message = "A routes entry that sets authorizer must not also set authorization_type or authorizer_id; authorizer already decides both."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      coalesce(r.authorizer, "x") != "identity_jwt" || var.identity_jwt != null
    ])
    error_message = "A routes entry sets authorizer = \"identity_jwt\" but identity_jwt is null, so there is no identity authorizer to attach."
  }

  validation {
    condition = alltrue([
      for k, r in var.routes :
      !coalesce(r.require_identity_jwt, false) || coalesce(r.authorizer, "x") != "NONE"
    ])
    error_message = "A routes entry cannot set require_identity_jwt = true together with authorizer = \"NONE\": NONE takes no authorizer, so the token would not be checked."
  }
}

variable "payload_format_version" {
  description = "Default Lambda proxy payload format version for integrations that do not set their own. 2.0 is the HTTP API native format."
  type        = string
  default     = "2.0"

  validation {
    condition     = contains(["1.0", "2.0"], var.payload_format_version)
    error_message = "payload_format_version must be 1.0 or 2.0."
  }
}

variable "throttling_burst_limit" {
  description = "Default route throttling burst limit on the $default stage: layer 1 of the estate's rate limiting, applied to every route that has no route_settings override."
  type        = number
  default     = 50

  validation {
    condition     = var.throttling_burst_limit >= 0 && floor(var.throttling_burst_limit) == var.throttling_burst_limit
    error_message = "throttling_burst_limit must be a non-negative whole number."
  }
}

variable "throttling_rate_limit" {
  description = "Default route steady-state requests per second on the $default stage, applied to every route that has no route_settings override."
  type        = number
  default     = 25

  validation {
    condition     = var.throttling_rate_limit >= 0
    error_message = "throttling_rate_limit must be non-negative."
  }
}

variable "route_settings" {
  description = <<-EOT
    Per-route stage settings, keyed by route key exactly as routes is, plus "$default" for the
    default route. An entry here overrides the stage's default_route_settings for that one route,
    which is how an expensive path gets a tighter limit than the rest of the API without lowering
    the whole stage.

    Use it to cap a webhook, MCP or other bursty route on its own and raise the stage default
    for everything else, so one caller cannot exhaust the limit every route shares.

    Per entry, every field optional, and an omitted field inherits the stage value:
      throttling_burst_limit   burst for this route only, else throttling_burst_limit
      throttling_rate_limit    requests per second for this route only, else throttling_rate_limit
      detailed_metrics_enabled per-route CloudWatch metrics for this route only, else
                               detailed_metrics_enabled

    The provider writes an omitted per-route throttle as 0, which throttles the route shut, so
    the module fills it from the stage value instead. An explicit 0 still blocks the route.

    A key that names no route is rejected: API Gateway accepts the setting and then silently
    applies it to nothing.
  EOT

  type = map(object({
    throttling_burst_limit   = optional(number)
    throttling_rate_limit    = optional(number)
    detailed_metrics_enabled = optional(bool)
  }))
  default = {}

  validation {
    condition = alltrue([
      for k, s in var.route_settings :
      s.throttling_burst_limit == null || (coalesce(s.throttling_burst_limit, 0) >= 0 && floor(coalesce(s.throttling_burst_limit, 0)) == coalesce(s.throttling_burst_limit, 0))
    ])
    error_message = "A route_settings throttling_burst_limit must be a non-negative whole number."
  }

  validation {
    condition = alltrue([
      for k, s in var.route_settings :
      s.throttling_rate_limit == null || coalesce(s.throttling_rate_limit, 0) >= 0
    ])
    error_message = "A route_settings throttling_rate_limit must be non-negative."
  }
}

variable "detailed_metrics_enabled" {
  description = "Publish per-route CloudWatch metrics from the $default stage. Off by default; each route becomes its own metric dimension when on, which with a per-prefix API is one dimension per prefix."
  type        = bool
  default     = false
}

variable "access_log_group_name" {
  description = "CloudWatch Logs group that receives the stage access log. Null means /aws/apigateway/<name>."
  type        = string
  default     = null
}

variable "access_log_retention_days" {
  description = "Retention of the access log group in days. Must be a value CloudWatch Logs accepts; 0 keeps logs forever."
  type        = number
  default     = 14

  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.access_log_retention_days)
    error_message = "access_log_retention_days must be one of the retention periods CloudWatch Logs supports (0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653)."
  }
}

variable "access_log_format" {
  description = "Fields of the JSON access log line, field name to $context variable. The stage stores jsonencode() of this map, keys sorted, so two consumers with the same set of fields have byte-identical formats regardless of how they order them. The default identifies the caller without logging an email or a token: jwtSub and jwtSid come from the native JWT authorizer's claims, lambdaSub, lambdaSid and authSource from the shared identity Lambda authorizer (identity_jwt lambda mode and staging-access-gate), and any of them is \"-\" when that authorizer did not run or did not set it. The request is identified by routeKey, the matched route template such as GET /items/{item_id}, never by the raw path: a path or query string can carry a token, so $context.path is rejected, and HTTP APIs have no query string variable to log."
  type        = map(string)
  default = {
    requestId               = "$context.requestId"
    requestTime             = "$context.requestTime"
    ip                      = "$context.identity.sourceIp"
    userAgent               = "$context.identity.userAgent"
    httpMethod              = "$context.httpMethod"
    routeKey                = "$context.routeKey"
    protocol                = "$context.protocol"
    status                  = "$context.status"
    responseLength          = "$context.responseLength"
    responseLatency         = "$context.responseLatency"
    integrationLatency      = "$context.integrationLatency"
    integrationStatus       = "$context.integrationStatus"
    integrationErrorMessage = "$context.integrationErrorMessage"
    authorizerError         = "$context.authorizer.error"
    jwtSub                  = "$context.authorizer.claims.sub"
    jwtSid                  = "$context.authorizer.claims.sid"
    lambdaSub               = "$context.authorizer.sub"
    lambdaSid               = "$context.authorizer.sid"
    authSource              = "$context.authorizer.auth_source"
    errorMessage            = "$context.error.message"
    errorType               = "$context.error.responseType"
  }

  validation {
    condition     = length(var.access_log_format) > 0
    error_message = "access_log_format must have at least one field; API Gateway rejects an empty access log format."
  }

  validation {
    condition     = alltrue([for k, v in var.access_log_format : startswith(v, "$context.")])
    error_message = "Every access_log_format value must be a $context.* variable."
  }

  validation {
    condition     = alltrue([for k, v in var.access_log_format : !strcontains(lower(v), "$context.path")])
    error_message = "access_log_format must not log $context.path: a raw path can carry a token or other secret. Log $context.routeKey, the matched route template, instead."
  }
}

variable "lambda_permission_statement_id" {
  description = "Default statement_id of the aws_lambda_permission that lets API Gateway invoke a function. Used verbatim when there is only one integration, and otherwise for the default_integration entry, with every other integration getting \"<this>-<key>\". That keeps an adopting consumer's existing permission at the statement id it already has in state, whether or not it names a default_integration. Changing it replaces the permission, a moment with no permission at all."
  type        = string
  default     = "AllowHttpApiInvoke"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-_]+$", var.lambda_permission_statement_id))
    error_message = "lambda_permission_statement_id may contain only letters, digits, hyphens and underscores."
  }
}

variable "disable_execute_api_endpoint" {
  description = "Turn off the default https://<api-id>.execute-api.<region>.amazonaws.com endpoint so the API is reachable only through its custom domain. Pair with authorizer_id when the staging access gate fronts the API."
  type        = bool
  default     = false

  validation {
    condition     = !var.disable_execute_api_endpoint || var.domain_name != null
    error_message = "disable_execute_api_endpoint = true without a domain_name leaves the API with no hostname at all."
  }
}

variable "authorizer_id" {
  description = "Id of an aws_apigatewayv2_authorizer on this API, typically staging-access-gate's http_api_authorizer_id. When set, every route the module creates gets authorization_type CUSTOM with this authorizer, $default included, unless that one route overrides it in routes. When null, every route is NONE. A route whose effective authorization_type is NONE or AWS_IAM never carries an authorizer id, since those types take none."
  type        = string
  default     = null
}

variable "cors_configuration" {
  description = <<-EOT
    CORS the API answers preflight with itself, instead of the function doing it. Null, the default,
    creates no cors_configuration block at all, which is what an API that handles CORS in the
    function has in state.

    Setting this makes API Gateway answer OPTIONS for every route without invoking any integration,
    so an application that already sets CORS headers in the function should leave it null rather
    than configure both and have them disagree.
  EOT

  type = object({
    allow_credentials = optional(bool)
    allow_headers     = optional(list(string))
    allow_methods     = optional(list(string))
    allow_origins     = optional(list(string))
    expose_headers    = optional(list(string))
    max_age           = optional(number)
  })
  default = null

  validation {
    condition     = var.cors_configuration == null || !coalesce(try(var.cors_configuration.allow_credentials, false), false) || !contains(coalesce(try(var.cors_configuration.allow_origins, []), []), "*")
    error_message = "cors_configuration cannot set allow_credentials = true together with allow_origins = [\"*\"]; browsers reject that pair and API Gateway will not send the header."
  }
}

variable "domain_name" {
  description = "Custom hostname for the API, for example api.example.com. Null creates no custom domain, mapping or DNS record; the API is then served from its execute-api endpoint."
  type        = string
  default     = null

  validation {
    condition     = var.domain_name == null || can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name))
    error_message = "domain_name must be a lowercase fully qualified hostname such as api.example.com."
  }
}

variable "certificate_arn" {
  description = "ARN of an issued ACM certificate in this region covering domain_name. Required when domain_name is set. Pass aws_acm_certificate_validation.<name>.certificate_arn rather than the certificate's own arn so the domain waits for validation; the certificate and its validation records stay with the consumer, see the README."
  type        = string
  default     = null

  validation {
    condition     = var.domain_name == null || var.certificate_arn != null
    error_message = "certificate_arn is required when domain_name is set: an API Gateway custom domain cannot exist without a certificate."
  }

  validation {
    condition     = var.certificate_arn == null || can(regex("^arn:aws[a-z-]*:acm:[a-z0-9-]+:[0-9]{12}:certificate/", var.certificate_arn))
    error_message = "certificate_arn must be an ACM certificate ARN (arn:aws:acm:<region>:<account>:certificate/<id>)."
  }
}

variable "zone_id" {
  description = "Route 53 hosted zone that domain_name lives in. When set, the module writes an alias A record for domain_name using the module's aws provider, so the zone must be in the same account and reachable with the same credentials as the API. Leave null and write the record yourself when the zone is elsewhere or written through a provider alias."
  type        = string
  default     = null

  validation {
    condition     = var.zone_id == null || var.domain_name != null
    error_message = "zone_id has no effect without a domain_name; remove one or set the other."
  }
}

variable "dns_record_enabled" {
  description = <<-EOT
    Plan time known override for whether the alias A record is written. Null, the default, derives it
    the historic way, from domain_name and zone_id both being non null, so a consumer that does not
    set this sees no plan change at all.

    Set it to a literal boolean when zone_id is unknown at plan time, which is what happens whenever
    the hosted zone is created by the same apply that reads its id. Terraform refuses to plan a count
    derived from an unknown value at all, with Invalid count argument, and a null test against an
    unknown id is exactly such a count. A boolean the consumer writes from inputs it already knows,
    for example its own custom_domain switch, is always known, so a fresh account can create the zone
    and the alias record in a single apply.

    zone_id and domain_name are still required when this is true. They are read at apply time rather
    than at plan time, so an unknown zone id does not fail the plan.
  EOT

  type    = bool
  default = null

  validation {
    condition     = var.dns_record_enabled != true || var.domain_name != null
    error_message = "dns_record_enabled is true but domain_name is null. The alias record needs a hostname to write; set domain_name or leave dns_record_enabled null."
  }
}

variable "domain_name_tags" {
  description = "Tags applied only to the custom domain resource, merged over tags. Exists so an adopting consumer can keep a Name tag its domain already carries."
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Tags applied to every taggable resource this module creates (API, stage, log group, custom domain). Provider default_tags still apply on top; leave empty to rely on them alone."
  type        = map(string)
  default     = {}
}

variable "identity_jwt" {
  description = <<-EOT
    Turn on gateway level enforcement of the identity module's access tokens. Null, the default,
    creates no authorizer and changes nothing, so an existing consumer that does not set it sees no
    plan change at all.

    Fields:
      issuer   the identity issuer, byte for byte the same string the identity module was given.
               API Gateway appends /.well-known/openid-configuration to it and fetches that during
               CreateAuthorizer, so it must be https, must not end in a slash, and must already be
               served when this authorizer is created
      audience the aud claim the identity function stamps. A token whose aud is anything else is
               refused
      name     optional authorizer name, defaults to "<var.name>-identity-jwt"
      audiences        optional, the full list the authorizer accepts when more than one is needed,
                       in both modes. Null means exactly [audience]
      identity_sources optional, defaults to ["$request.header.Authorization"], which is where a
                       bearer token belongs. API Gateway requires every listed identity source to be
                       present or it answers 401 without evaluating the token
      authorizer_id    optional. An authorizer that already exists on this API, to attach instead of
                       creating one. Pass module.identity.authorizer_id here when the identity
                       module is already making one: its authorizer polls the discovery document
                       before creating itself, which is a stronger ordering guarantee than
                       identity_jwt_depends_on gives, and two authorizers validating the same issuer
                       and audience differ in nothing but their names. issuer and audience are still
                       required, because they are what the validations check the configuration
                       against, but nothing here reads them when this is set

      mode     optional, "native" (the default) or "lambda".

               native is API Gateway's own JWT authorizer: no function, no per request cost, and
               the gateway refuses any bearer that is not a well formed JWT before the request
               reaches anything of ours. That last property is the problem it cannot solve, because
               an agent API key is not a JWT.

               lambda builds a REQUEST authorizer on this API from the same source the staging
               access gate runs, so the admission a product sees in staging is the admission it
               gets in production: the same RS256 verification against the issuer's JWKS, the same
               cached key set and fetch timeout, the same claims context, and api_key_prefixes
               bearers passed through for the function to verify itself. It has no gate cookie and
               no origin secret; the token is the only admission.

      api_key_prefixes   optional list of bearer token prefixes, for example ["wpk_"]. A bearer on
                         an enforced route starting with one of these is allowed through with no
                         claims context, so the function must verify the key itself. Empty, the
                         default, denies any non-JWT bearer. lambda mode only: native mode cannot
                         honour it, and the module refuses the combination rather than accepting a
                         setting that would silently do nothing. A lambda_authorizers entry with
                         identity = true also honours it, in either mode
      result_ttl_seconds optional, must be 0 or null. The lambda authorizer declares no identity
                         source, because API Gateway answers 401 without invoking it whenever a
                         listed source is missing, and a CORS preflight never carries a token.
                         API Gateway only accepts an uncached authorizer without identity sources
      jwks_url              optional override of the derived JWKS URL. lambda mode only
      jwks_ttl_seconds      optional, how long a fetched key set is reused. Default 300. lambda only
      clock_skew_seconds    optional leeway on exp and nbf. Default 60. lambda mode only
      jwks_fetch_timeout_ms optional, how long one JWKS fetch may take before it is aborted.
                            Default 4000, which has to cover a cold identity function. Between 500
                            and 10000, and comfortably below the 10 second function timeout.
                            lambda mode only
      signing_public_keys   optional list of the issuer's PEM public keys, normally
                            module.identity.signing_public_keys_pem. They are packaged with the
                            function and matched by the kid webbpulse.identity derives, so a token
                            they signed verifies with no JWKS fetch and a cold authorizer never
                            waits on a cold identity function. Any other kid still takes the JWKS
                            path. Empty, the default, changes nothing. lambda mode only
      lambda_function_name       optional name for the authorizer function, defaults to
                                 "<var.name>-identity-authorizer". lambda mode only
      lambda_log_retention_days  optional retention on the authorizer's log group. Default 14

    Set in production; leave null in staging, where the access gate's Lambda authorizer enforces the
    same token on the routes named by the identity_jwt_route_keys output.
  EOT

  type = object({
    issuer           = string
    audience         = string
    name             = optional(string)
    audiences        = optional(list(string))
    identity_sources = optional(list(string))
    authorizer_id    = optional(string)

    mode = optional(string)

    api_key_prefixes   = optional(list(string), [])
    result_ttl_seconds = optional(number, 0)

    jwks_url              = optional(string)
    jwks_ttl_seconds      = optional(number)
    clock_skew_seconds    = optional(number)
    jwks_fetch_timeout_ms = optional(number)
    signing_public_keys   = optional(list(string), [])

    lambda_function_name      = optional(string)
    lambda_log_retention_days = optional(number, 14)
  })
  default = null

  validation {
    condition     = var.identity_jwt == null || startswith(coalesce(try(var.identity_jwt.issuer, null), "https://x"), "https://")
    error_message = "identity_jwt.issuer must be an https URL: API Gateway fetches the discovery document over the public internet and will not accept a plaintext issuer."
  }

  validation {
    condition     = var.identity_jwt == null || !endswith(coalesce(try(var.identity_jwt.issuer, null), "x"), "/")
    error_message = "identity_jwt.issuer must not end with a trailing slash. API Gateway appends /.well-known/openid-configuration to it, and a trailing slash yields a double slash that fetches nothing."
  }

  validation {
    condition     = var.identity_jwt == null || length(coalesce(try(var.identity_jwt.audience, null), "")) > 0
    error_message = "identity_jwt.audience must not be empty: the authorizer matches the token's aud claim against it."
  }

  validation {
    condition     = var.identity_jwt == null || length(coalesce(try(var.identity_jwt.audiences, null), ["x"])) > 0
    error_message = "identity_jwt.audiences must be null or a non-empty list."
  }

  validation {
    condition     = var.identity_jwt == null || length(coalesce(try(var.identity_jwt.identity_sources, null), ["x"])) > 0
    error_message = "identity_jwt.identity_sources must be null or a non-empty list; an empty list makes the authorizer accept a request carrying no token at all."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.mode, null), "native") != "lambda" || (try(var.identity_jwt.identity_sources, null) == null && coalesce(try(var.identity_jwt.result_ttl_seconds, null), 0) == 0)
    error_message = "identity_jwt in lambda mode takes no identity_sources and a result_ttl_seconds of 0. A listed identity source makes API Gateway answer 401 to every CORS preflight without invoking the function, and an authorizer with no identity source cannot cache."
  }

  validation {
    condition     = var.identity_jwt == null || contains(["native", "lambda"], coalesce(try(var.identity_jwt.mode, null), "native"))
    error_message = "identity_jwt.mode must be native or lambda."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.mode, null), "native") == "lambda" || anytrue([for a in values(var.lambda_authorizers) : a.identity]) || length(coalesce(try(var.identity_jwt.api_key_prefixes, null), [])) == 0
    error_message = "identity_jwt.api_key_prefixes needs mode = \"lambda\" or a lambda_authorizers entry with identity = true. API Gateway's native JWT authorizer rejects any bearer that is not a JWT before the request reaches anything of ours, so the prefixes would silently admit nothing and agent keys would keep getting 401."
  }

  validation {
    condition     = var.identity_jwt == null || alltrue([for p in coalesce(try(var.identity_jwt.api_key_prefixes, null), []) : trimspace(p) != ""])
    error_message = "identity_jwt.api_key_prefixes must not contain an empty prefix: an empty prefix matches every bearer token and lets any string past the token check."
  }

  validation {
    condition     = var.identity_jwt == null || alltrue([for p in coalesce(try(var.identity_jwt.api_key_prefixes, null), []) : !startswith(lower(trimspace(p)), "ey")])
    error_message = "identity_jwt.api_key_prefixes must not start with ey: that is the base64url of a JWT header, so such a prefix would pass real access tokens through unverified."
  }

  validation {
    condition     = var.identity_jwt == null || (coalesce(try(var.identity_jwt.result_ttl_seconds, null), 300) >= 0 && coalesce(try(var.identity_jwt.result_ttl_seconds, null), 300) <= 3600)
    error_message = "identity_jwt.result_ttl_seconds must be between 0 and 3600, the range API Gateway accepts for an authorizer result cache."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.jwks_ttl_seconds, null), 300) > 0
    error_message = "identity_jwt.jwks_ttl_seconds must be greater than zero."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.clock_skew_seconds, null), 60) >= 0
    error_message = "identity_jwt.clock_skew_seconds must not be negative."
  }

  validation {
    condition     = var.identity_jwt == null || (coalesce(try(var.identity_jwt.jwks_fetch_timeout_ms, null), 4000) >= 500 && coalesce(try(var.identity_jwt.jwks_fetch_timeout_ms, null), 4000) <= 10000)
    error_message = "identity_jwt.jwks_fetch_timeout_ms must be between 500 and 10000. Below 500 a cold identity function cannot serve the key set in time and the first authorized call after the TTL expires is denied; above 10000 the fetch outlives the authorizer function itself."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.mode, null), "native") == "lambda" || anytrue([for a in values(var.lambda_authorizers) : a.identity]) || try(var.identity_jwt.jwks_url, null) == null
    error_message = "identity_jwt.jwks_url needs mode = \"lambda\" or a lambda_authorizers entry with identity = true. The native JWT authorizer derives the key set from the issuer's discovery document and has nowhere to put an override."
  }

  validation {
    condition     = var.identity_jwt == null || coalesce(try(var.identity_jwt.mode, null), "native") == "lambda" || anytrue([for a in values(var.lambda_authorizers) : a.identity]) || length(coalesce(try(var.identity_jwt.signing_public_keys, null), [])) == 0
    error_message = "identity_jwt.signing_public_keys needs mode = \"lambda\" or a lambda_authorizers entry with identity = true. The native JWT authorizer always reads the key set from the issuer's JWKS and has nowhere to package keys."
  }

  validation {
    condition     = var.identity_jwt == null || alltrue([for k in coalesce(try(var.identity_jwt.signing_public_keys, null), []) : startswith(trimspace(k), "-----BEGIN PUBLIC KEY-----")])
    error_message = "identity_jwt.signing_public_keys must be PEM SubjectPublicKeyInfo public keys, each starting with -----BEGIN PUBLIC KEY-----, as aws_kms_public_key's public_key_pem returns them."
  }
}

variable "lambda_authorizers" {
  description = <<-EOT
    Named REQUEST authorizers on this API, keyed by the name a routes entry selects with its
    authorizer field. Empty, the default, creates nothing, so an existing consumer sees no plan
    change at all.

    Per entry:
      identity             optional, false by default. True runs this module's identity Lambda
                           authorizer function, built from var.identity_jwt exactly as lambda mode
                           builds it, api_key_prefixes and signing_public_keys included, behind
                           this authorizer. It needs identity_jwt set but not mode = "lambda", so a
                           native mode API can keep its JWT routes native and send only the routes
                           that carry API keys here
      lambda_function_name name of an existing authorizer function, for the invoke permission.
                           Required, with lambda_invoke_arn, when identity is false
      lambda_invoke_arn    that function's invoke_arn
      name                 optional authorizer name, defaults to "<var.name>-<key>"
      result_ttl_seconds   optional, 0 by default, which is the uncached path. Between 0 and 3600.
                           Anything above 0 caches the decision and its context per distinct value
                           of identity_sources, so a revoked or expired token keeps its cached
                           answer for up to this long. 300 suits a key or token whose own lifetime
                           is far longer
      identity_sources     optional, null by default. Required when result_ttl_seconds is above 0,
                           and then the cache key, normally ["$request.header.Authorization"].
                           API Gateway answers 401 without invoking the function whenever a listed
                           source is missing, so set cors_configuration: API Gateway then answers
                           CORS preflights itself instead of sending them to the authorizer
      payload_format_version   optional, "2.0" by default; the identity function reads 2.0
      enable_simple_responses  optional, true by default; the identity function answers
                               isAuthorized

    The module creates each authorizer's aws_lambda_permission, statement id
    "AllowHttpApiAuthorizerInvoke-<key>", scoped to that authorizer.
  EOT

  type = map(object({
    identity                = optional(bool, false)
    lambda_function_name    = optional(string)
    lambda_invoke_arn       = optional(string)
    name                    = optional(string)
    result_ttl_seconds      = optional(number, 0)
    identity_sources        = optional(list(string))
    payload_format_version  = optional(string, "2.0")
    enable_simple_responses = optional(bool, true)
  }))
  default = {}

  validation {
    condition     = alltrue([for k, _ in var.lambda_authorizers : can(regex("^[a-zA-Z0-9_-]{1,64}$", k)) && !contains(["NONE", "identity_jwt"], k)])
    error_message = "Every lambda_authorizers key must be 1 to 64 letters, digits, hyphens or underscores, and must not be NONE or identity_jwt, which a routes entry's authorizer already uses."
  }

  validation {
    condition = alltrue([
      for k, a in var.lambda_authorizers :
      a.identity ? (a.lambda_function_name == null && a.lambda_invoke_arn == null) : (a.lambda_function_name != null && a.lambda_invoke_arn != null)
    ])
    error_message = "Every lambda_authorizers entry sets either identity = true or both lambda_function_name and lambda_invoke_arn, never both."
  }

  validation {
    condition = alltrue([
      for k, a in var.lambda_authorizers :
      a.lambda_invoke_arn == null || can(regex("^arn:aws[a-z-]*:apigateway:[a-z0-9-]+:lambda:path/2015-03-31/functions/arn:aws[a-z-]*:lambda:", coalesce(a.lambda_invoke_arn, "x")))
    ])
    error_message = "A lambda_authorizers entry's lambda_invoke_arn must be the function's invoke_arn, not its plain arn."
  }

  validation {
    condition     = alltrue([for k, a in var.lambda_authorizers : a.result_ttl_seconds >= 0 && a.result_ttl_seconds <= 3600])
    error_message = "A lambda_authorizers entry's result_ttl_seconds must be between 0 and 3600, the range API Gateway accepts for an authorizer result cache."
  }

  validation {
    condition = alltrue([
      for k, a in var.lambda_authorizers :
      a.result_ttl_seconds == 0 || length(coalesce(a.identity_sources, [])) > 0
    ])
    error_message = "A lambda_authorizers entry with result_ttl_seconds above 0 needs identity_sources: API Gateway keys the cache on them and refuses a cached authorizer without one."
  }

  validation {
    condition     = alltrue([for k, a in var.lambda_authorizers : a.identity_sources == null || length(coalesce(a.identity_sources, ["x"])) > 0])
    error_message = "A lambda_authorizers entry's identity_sources must be null or a non-empty list."
  }

  validation {
    condition     = alltrue([for k, a in var.lambda_authorizers : contains(["1.0", "2.0"], a.payload_format_version)])
    error_message = "A lambda_authorizers entry's payload_format_version must be 1.0 or 2.0."
  }

  validation {
    condition     = alltrue([for k, a in var.lambda_authorizers : !a.identity || (a.payload_format_version == "2.0" && a.enable_simple_responses)])
    error_message = "A lambda_authorizers entry with identity = true must keep payload_format_version 2.0 and enable_simple_responses true: that is what the identity function reads and answers."
  }
}

variable "stable_identity_jwt_route_addresses" {
  description = <<-EOT
    Keep every route that sets require_identity_jwt at aws_apigatewayv2_route.identity_jwt[<key>]
    even while identity_jwt is null, so setting identity_jwt later updates those routes in place
    instead of destroying them at aws_apigatewayv2_route.this[<key>] and creating them again.

    This changes addresses only. While identity_jwt is null the routes keep exactly the
    authorization they have without this input: CUSTOM behind authorizer_id where it is set, NONE
    where it is not, or whatever the routes entry itself selects.

    False, the default, changes nothing. An API that already has marked routes while identity_jwt
    is null must add one moved block per marked key to its root module in the same apply that sets
    this to true, or those routes are replaced once. The README shows the block.
  EOT

  type     = bool
  default  = false
  nullable = false
}

variable "identity_jwt_depends_on" {
  description = <<-EOT
    What must already exist and already answer before the JWT authorizer is created. Pass scalar
    attributes of the identity function, such as a lambda-api module's alias_arn and version, or
    a lambda-function module's function_arn: each one carries its dependency on the resources
    that produce it.

    This module already orders its own routes before the authorizer, so this is not about the
    routes. It is about the function behind them: UpdateFunctionConfiguration returns while
    LastUpdateStatus is still InProgress, an auto_deploy stage deploys asynchronously, and a
    container image function under the Lambda Web Adapter takes seconds to cold start. Any one of
    them makes CreateAuthorizer fetch a 404, and the failure is the same BadRequestException as
    having no route at all.

    Whole module or resource values are refused. Depending on a whole lambda-api module also
    pulls in its live-alias check, and production plans that did so failed with a Terraform
    Cycle (PLAT-540).

    Leave it empty when the identity function is applied in an earlier run.
  EOT

  type    = any
  default = []

  validation {
    condition     = alltrue([for dependency in var.identity_jwt_depends_on : can(tostring(dependency))])
    error_message = "identity_jwt_depends_on takes scalar attributes only, such as module.lambda_api.alias_arn and module.lambda_api.version, never a whole module or resource: depending on a whole lambda-api module is a Terraform Cycle through its live-alias check (PLAT-540)."
  }
}
