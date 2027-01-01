variable "name" {
  description = "Base name for everything this module creates, for example carmodpicker-production-frontend. It is the S3 bucket name and the origin access control name unless bucket_name or origin_access_control_name override them, so it has to be a valid bucket name."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.name))
    error_message = "name must be 3 to 63 characters of lowercase letters, digits and hyphens, starting and ending with a letter or digit, so it can be used as an S3 bucket name."
  }
}

variable "bucket_name" {
  description = "S3 bucket that holds the built site. Defaults to name."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.bucket_name == null || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be 3 to 63 characters of lowercase letters, digits, dots and hyphens, starting and ending with a letter or digit."
  }
}

variable "origin_access_control_name" {
  description = "Name of the CloudFront origin access control that signs requests to the bucket. Defaults to name."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.origin_access_control_name == null || can(regex("^.{1,64}$", var.origin_access_control_name))
    error_message = "origin_access_control_name must be 1 to 64 characters."
  }
}

variable "bucket_policy_sid" {
  description = "Statement id of the bucket policy statement that lets CloudFront read the bucket. Only matters when adopting an existing bucket whose policy already has a Sid: match it and the policy plans as a no-op."
  type        = string
  default     = "AllowCloudFrontServicePrincipal"

  validation {
    condition     = can(regex("^[A-Za-z0-9]{1,100}$", var.bucket_policy_sid))
    error_message = "bucket_policy_sid must be 1 to 100 letters and digits; S3 rejects anything else."
  }
}

variable "origin_id" {
  description = "origin_id of the S3 origin inside the distribution. Changing it on an existing distribution is an in-place update, but every behavior references it, so match the current value when adopting."
  type        = string
  default     = "s3-frontend"

  validation {
    condition     = length(var.origin_id) > 0 && length(var.origin_id) <= 128
    error_message = "origin_id must be 1 to 128 characters."
  }
}

variable "aliases" {
  description = "Alternate domain names served by the distribution, for example [\"www.example.com\", \"example.com\"]. The first entry is treated as the canonical host and becomes the frontend_url output. Empty means the site is served from the CloudFront default hostname with the default certificate."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for h in var.aliases : can(regex("^(\\*\\.)?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", h))])
    error_message = "Every alias must be a lowercase DNS hostname without a trailing dot, optionally starting with *."
  }

  validation {
    condition     = length(distinct(var.aliases)) == length(var.aliases)
    error_message = "aliases contains a duplicate hostname."
  }
}

variable "acm_certificate_arn" {
  description = "ARN of a validated ACM certificate in us-east-1 that covers every alias. Required when aliases is non-empty and ignored when it is empty. This module does not create the certificate: see the README for why it stays with the consumer."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.acm_certificate_arn == null || can(regex("^arn:aws:acm:us-east-1:[0-9]{12}:certificate/", var.acm_certificate_arn))
    error_message = "acm_certificate_arn must be an ACM certificate in us-east-1; CloudFront accepts certificates from no other region."
  }

  validation {
    condition     = length(var.aliases) == 0 || var.acm_certificate_arn != null
    error_message = "acm_certificate_arn is required when aliases is set: CloudFront refuses alternate domain names on the default certificate."
  }
}

variable "minimum_protocol_version" {
  description = "Minimum TLS version viewers must speak when a custom certificate is in use. Ignored without aliases."
  type        = string
  default     = "TLSv1.2_2021"

  validation {
    condition     = contains(["TLSv1.2_2018", "TLSv1.2_2019", "TLSv1.2_2021", "TLSv1.3_2025"], var.minimum_protocol_version)
    error_message = "minimum_protocol_version must be one of TLSv1.2_2018, TLSv1.2_2019, TLSv1.2_2021 or TLSv1.3_2025."
  }
}

variable "price_class" {
  description = "CloudFront price class."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be PriceClass_100, PriceClass_200 or PriceClass_All."
  }
}

variable "default_root_object" {
  description = "Object served for the bare root URL. Also the SPA shell that 403 and 404 responses fall back to, and the path of the unsigned fallback behavior when an access gate is attached."
  type        = string
  default     = "index.html"

  validation {
    condition     = length(var.default_root_object) > 0 && !startswith(var.default_root_object, "/")
    error_message = "default_root_object must be a non-empty object key without a leading slash, for example index.html."
  }
}

variable "ipv6_enabled" {
  description = "Whether the distribution answers over IPv6. Note that AAAA records are only created when create_aaaa_records is also true."
  type        = bool
  default     = true
}

variable "comment" {
  description = "Optional comment shown in the CloudFront console."
  type        = string
  default     = null
  nullable    = true
}

variable "cache_mode" {
  description = "How the S3 behaviors configure caching. policies uses cache_policy_id, origin_request_policy_id and response_headers_policy_id (the current CloudFront model). forwarded_values uses the legacy forwarded_values block plus min_ttl, default_ttl and max_ttl from the forwarded_values variable. Switching an existing distribution between the two is an in-place update, not a replacement, but match the current model when adopting."
  type        = string
  default     = "policies"

  validation {
    condition     = contains(["policies", "forwarded_values"], var.cache_mode)
    error_message = "cache_mode must be policies or forwarded_values."
  }
}

variable "index_cache_mode" {
  description = "How the SPA shell behavior at /<default_root_object> configures caching. Defaults to cache_mode, so a consumer that never sets it sees no change. Set it when the live distribution mixes the two models, which is what happens when a hand-written default behavior kept its legacy forwarded_values block while the SPA shell behavior was added later with a managed cache policy. Only meaningful when access_gate is set, because the SPA shell behavior exists only then."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.index_cache_mode == null || contains(["policies", "forwarded_values"], var.index_cache_mode)
    error_message = "index_cache_mode must be policies or forwarded_values, or null to follow cache_mode."
  }
}

variable "index_cache_policies" {
  description = "Cache, origin request and response headers policies for the SPA shell behavior when its effective cache mode is policies. Leave it null and the behavior reuses cache_policy_id, origin_request_policy_id and response_headers_policy_id, which is what every consumer written before this input got. Set it to pin the SPA shell behavior on its own: { cache_policy_id = \"658327ea-f89d-4fab-a63d-7e88639e58f6\" } gives that behavior a cache policy and no origin request policy, which is the shape a hand-written SPA shell behavior usually has. A null response_headers_policy_id member falls back to the policy the other S3 behaviors carry, so the shell is never served without security headers unless security_headers.enabled is false and response_headers_policy_id is null."
  type = object({
    cache_policy_id            = optional(string)
    origin_request_policy_id   = optional(string)
    response_headers_policy_id = optional(string)
  })
  default  = null
  nullable = true

  validation {
    condition     = var.index_cache_policies == null || var.index_cache_policies.cache_policy_id != null
    error_message = "index_cache_policies.cache_policy_id is required when index_cache_policies is set; CloudFront needs a cache policy on a behavior that uses the policy model."
  }
}

variable "cache_policy_id" {
  description = "Cache policy for the S3 behaviors when cache_mode is policies. Defaults to the AWS managed CachingOptimized policy."
  type        = string
  default     = "658327ea-f89d-4fab-a63d-7e88639e58f6"
  nullable    = true

  validation {
    condition     = var.cache_mode != "policies" || var.cache_policy_id != null
    error_message = "cache_policy_id is required when cache_mode is policies."
  }
}

variable "origin_request_policy_id" {
  description = "Optional origin request policy for the S3 behaviors when cache_mode is policies, for example the AWS managed CORS-S3Origin policy 88a5eaf4-2fd4-4709-b370-b4c650ea3fcf."
  type        = string
  default     = null
  nullable    = true
}

variable "response_headers_policy_id" {
  description = "Response headers policy for the S3 behaviors, in either cache_mode: the default behavior, every public_paths behavior and the SPA shell behavior. Null, the default, attaches the policy this module builds from security_headers. Set it to use your own policy instead, for example the AWS managed SecurityHeadersPolicy 67f7725c-6f97-4210-82d7-5512b31e9d03; it always wins, and the module then builds no policy of its own."
  type        = string
  default     = null
  nullable    = true
}

variable "forwarded_values" {
  description = "Legacy cache settings for the S3 behaviors, used only when cache_mode is forwarded_values. The defaults reproduce a distribution that forwards no query string and no cookies with TTLs of 0, 86400 and 31536000 seconds."
  type = object({
    query_string    = optional(bool, false)
    cookies_forward = optional(string, "none")
    headers         = optional(list(string))
    min_ttl         = optional(number, 0)
    default_ttl     = optional(number, 86400)
    max_ttl         = optional(number, 31536000)
  })
  default = {}

  validation {
    condition     = contains(["none", "all", "whitelist"], var.forwarded_values.cookies_forward)
    error_message = "forwarded_values.cookies_forward must be none, all or whitelist."
  }

  validation {
    condition     = var.forwarded_values.min_ttl <= var.forwarded_values.default_ttl && var.forwarded_values.default_ttl <= var.forwarded_values.max_ttl
    error_message = "forwarded_values TTLs must satisfy min_ttl <= default_ttl <= max_ttl."
  }
}

variable "spa_fallback_error_codes" {
  description = "Origin error codes that CloudFront turns into a 200 response carrying the default root object, so client-side routes resolve. S3 returns 403 for missing keys when the bucket denies ListBucket, which is why both 403 and 404 are listed."
  type        = list(number)
  default     = [403, 404]

  validation {
    condition     = alltrue([for c in var.spa_fallback_error_codes : contains([400, 403, 404, 405, 414, 416, 500, 501, 502, 503, 504], c)])
    error_message = "spa_fallback_error_codes may only contain codes CloudFront supports for custom error responses: 400, 403, 404, 405, 414, 416, 500, 501, 502, 503, 504."
  }
}

variable "not_found_page_path" {
  description = "Optional path of an object in the bucket, such as /404.html, that CloudFront serves with a real 404 status for a missing key. When set, 404 is dropped from the SPA fallback, a 404 custom error response serves this page, and CloudFront is granted s3:ListBucket so a missing key reaches CloudFront as 404 rather than 403. 403 handling is unchanged. Null, the default, keeps the SPA fallback for 404 and plans no change. Only for a site that prerenders every route: a client-side route with no object behind it gets this page with a 404."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.not_found_page_path == null || can(regex("^/[^*?#]+$", var.not_found_page_path))
    error_message = "not_found_page_path must start with / and name one object, for example /404.html, with no wildcard, query or fragment."
  }
}

variable "missing_objects_return_404" {
  description = "Grant CloudFront s3:ListBucket on the bucket, scoped to this distribution, so S3 answers a missing key with 404 rather than 403. Use it where a client must tell a missing object from a forbidden one, such as per-tenant JSON documents. A 404 listed in spa_fallback_error_codes still becomes the SPA shell with a 200, so pair it with spa_fallback_error_codes = [] or [403] to let the 404 reach the viewer. access_gate and not_found_page_path already grant the same statement. False, the default, plans no change."
  type        = bool
  default     = false
  nullable    = false
}

variable "error_caching_min_ttl" {
  description = "Seconds CloudFront caches the SPA fallback response for each error code in spa_fallback_error_codes, and the not_found_page_path response when that is set."
  type        = number
  default     = 0

  validation {
    condition     = var.error_caching_min_ttl >= 0
    error_message = "error_caching_min_ttl must be zero or positive."
  }
}

variable "viewer_request_function_arn" {
  description = "Optional CloudFront Function to associate as viewer-request on the default behavior, for example an apex to www redirect or a URI rewrite. The function is not created here so consumers keep their own code. Ignored when access_gate is set: the gate's function wraps the application handler and takes its place."
  type        = string
  default     = null
  nullable    = true
}

variable "access_gate" {
  description = "Outputs of a staging-access-gate module instance. When set, the distribution gains the login origin, an ordered behavior for the auth path pattern, an unsigned behavior for the SPA shell, trusted_key_groups on the default behavior, and the gate's viewer-request function on every behavior. It also maps 403 to the gate's sign-in-required page on the login origin instead of the SPA shell, drops 403 from the SPA fallback, and grants CloudFront s3:ListBucket so a missing key is a 404 that still falls back to the shell. With api_origin also set the distribution is built differently, for staging gates only: the default behavior drops trusted_key_groups and relies on the gate function, which needs a gate built with unsigned_document_routes = true and its unsigned_document_routes member set; each signed_path_patterns entry (required then, for example /assets/*, and refused without api_origin) becomes an ordered behavior with trusted_key_groups and no function, after every other ordered behavior; there is no 403 sign-in error page, so the API's own 403 reaches the viewer; sign_spa_shell is refused; and the module-built response headers policy adds X-Robots-Tag noindex, nofollow. session_required_path defaults to <auth_path_pattern without its trailing *>session-required, which is what the gate's session_required_path output holds. sign_spa_shell, false by default, also puts trusted_key_groups on the SPA shell behavior, so CloudFront verifies the session cookie's signature there as well instead of the gate function only reading the policy's expiry; a viewer without a valid session then gets the sign-in-required page instead of a 302 to login. The api_origin_domain_name, api_path_pattern and origin_verify_header_name members are optional and null by default: leave them null and the frontend calls the API directly at its own hostname, which is the shape the gate's authorizer is built for. Set all three to also proxy the API through this distribution. The API behavior requires the gate's signed cookie and forwards it, which is what the authorizer admits the request on; since 2.83.0 no origin verification header is sent, and origin_verify_header_name is accepted only so existing callers still plan."
  type = object({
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
  })
  default  = null
  nullable = true

  validation {
    condition = var.access_gate == null || alltrue([
      for p in try(var.access_gate.signed_path_patterns, []) :
      length(p) > 0 && !contains(["*", "/*", "/"], p) && p != var.access_gate.auth_path_pattern
    ])
    error_message = "access_gate.signed_path_patterns must be CloudFront path patterns narrower than the whole site, such as /assets/* or *.js, and must not repeat auth_path_pattern."
  }

  validation {
    condition     = var.access_gate == null || can(regex("^/.+\\*$", var.access_gate.auth_path_pattern))
    error_message = "access_gate.auth_path_pattern must be a CloudFront path pattern such as /_auth/*."
  }

  validation {
    condition     = var.access_gate == null ? true : var.access_gate.session_required_path == null ? true : startswith(var.access_gate.session_required_path, trimsuffix(var.access_gate.auth_path_pattern, "*"))
    error_message = "access_gate.session_required_path must sit under auth_path_pattern, so CloudFront fetches the 403 page from the login origin through the unsigned auth behavior."
  }

  validation {
    condition = var.access_gate == null || (
      (var.access_gate.api_origin_domain_name == null && var.access_gate.api_path_pattern == null && var.access_gate.origin_verify_header_name == null) ||
      (var.access_gate.api_origin_domain_name != null && var.access_gate.api_path_pattern != null && var.access_gate.origin_verify_header_name != null)
    )
    error_message = "access_gate.api_origin_domain_name, api_path_pattern and origin_verify_header_name go together: set all three to proxy the API through this distribution, or none of them to have the frontend call the API host directly."
  }

  validation {
    condition     = var.access_gate == null || var.access_gate.api_path_pattern == null || can(regex("^/.+\\*$", var.access_gate.api_path_pattern))
    error_message = "access_gate.api_path_pattern must be a CloudFront path pattern such as /api/*."
  }

  validation {
    condition     = var.access_gate == null || var.access_gate.login_origin_id != var.origin_id
    error_message = "access_gate.login_origin_id and origin_id must be different strings; they are two origins on one distribution."
  }

  validation {
    condition = var.access_gate == null || var.access_gate.api_origin_domain_name == null || (
      var.access_gate.api_origin_id != var.origin_id && var.access_gate.api_origin_id != var.access_gate.login_origin_id
    )
    error_message = "In proxy mode access_gate.api_origin_id must differ from origin_id and from access_gate.login_origin_id."
  }
}

variable "api_origin" {
  description = "Serve an API same-origin under this distribution, so a browser calls <site>/api/* with no CORS preflight and over HTTP/2 or HTTP/3. Null, the default, plans no change. When set, the distribution gains a custom origin for domain_name (an API host such as api.example.com, reached over HTTPS only with TLSv1.2) and an ordered behavior for path_pattern, ahead of every other, that allows every method, caches nothing (the managed CachingDisabled policy) and forwards every viewer header but Host, every cookie and the query string (the managed AllViewerExceptHostHeader policy), so the API sees the same request it would get at its own host. CloudFront custom error responses are distribution-wide and would rewrite the API's own 403 and 404, so with api_origin set the module renders none: spa_fallback_error_codes is ignored, not_found_page_path is refused, and SPA routes must be resolved by the viewer-request function instead, which is what viewer_request_function.prerendered_paths does (it is required when viewer_request_function is set; a viewer_request_function_arn or an access gate handler must do the same). CloudFront is granted s3:ListBucket so a missing asset is a plain 404. With access_gate set the API behavior carries neither trusted_key_groups nor the gate function, because the API's own gate authorizer checks the forwarded cookie exactly as on a direct call. The default behavior drops trusted_key_groups and the gate's 403 sign-in page, so the API's own 403 responses reach the viewer unchanged; the gate function then enforces the session on HTML routes and refuses every other path, and access_gate.signed_path_patterns keeps the static bundle signature-verified (see access_gate). The access_gate api_* proxy members are refused alongside api_origin. read_timeout is the origin response timeout in seconds, 30 by default, which already covers an API Gateway integration's 29 second limit; values above 60 need an AWS quota increase and are refused. Header values that must stay secret, such as an origin verification header, go in api_origin_custom_headers."
  type = object({
    domain_name  = string
    path_pattern = optional(string, "/api/*")
    origin_id    = optional(string, "api")
    read_timeout = optional(number, 30)
  })
  default  = null
  nullable = true

  validation {
    condition     = var.api_origin == null || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.api_origin.domain_name))
    error_message = "api_origin.domain_name must be a bare host name such as api.example.com, with no scheme, port or path."
  }

  validation {
    condition     = var.api_origin == null || can(regex("^/[^*]+\\*$", var.api_origin.path_pattern))
    error_message = "api_origin.path_pattern must be a CloudFront path pattern with one trailing wildcard, such as /api/*."
  }

  validation {
    condition     = var.api_origin == null || (var.api_origin.read_timeout >= 1 && var.api_origin.read_timeout <= 60 && floor(var.api_origin.read_timeout) == var.api_origin.read_timeout)
    error_message = "api_origin.read_timeout must be a whole number of seconds from 1 to 60."
  }

  validation {
    condition     = var.api_origin == null || var.api_origin.origin_id != var.origin_id
    error_message = "api_origin.origin_id and origin_id must be different strings; they are two origins on one distribution."
  }
}

variable "api_origin_custom_headers" {
  description = "Headers CloudFront adds to every request it sends to api_origin, as name => value, such as an origin verification secret the API checks before it trusts a forwarded client address. Sensitive, so values stay out of plan output; they are still stored in state, as every CloudFront origin header is. Empty, the default, adds none. Ignored without api_origin."
  type        = map(string)
  default     = {}
  nullable    = false
  sensitive   = true

  validation {
    condition     = alltrue([for name in keys(var.api_origin_custom_headers) : can(regex("^[A-Za-z0-9-]+$", name))])
    error_message = "api_origin_custom_headers names must be header field names: letters, digits and hyphens."
  }
}

variable "public_paths" {
  description = "CloudFront path patterns served from the S3 origin without the access gate, for documents that have to answer anonymously such as /.well-known/terraform.json. With access_gate set, each becomes an ordered behavior ahead of every other, with the default behavior's cache settings but no trusted_key_groups and no viewer-request function. Without a gate the default behavior already serves them anonymously, so nothing is rendered. Only public content belongs here: every object matching a pattern is readable by anyone."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for p in var.public_paths : startswith(p, "/") && length(p) > 1])
    error_message = "Every public_paths entry must be a CloudFront path pattern starting with a slash, such as /.well-known/terraform.json."
  }

  validation {
    condition     = alltrue([for p in var.public_paths : !contains(["/*", "/**", "/*.*"], p)])
    error_message = "public_paths must not match the whole site: that would take the entire distribution out from behind the access gate."
  }

  validation {
    condition     = length(distinct(var.public_paths)) == length(var.public_paths)
    error_message = "public_paths contains the same pattern twice."
  }

  validation {
    condition     = var.access_gate == null || !contains(var.public_paths, try(var.access_gate.auth_path_pattern, ""))
    error_message = "public_paths must not repeat access_gate.auth_path_pattern; that path belongs to the gate's login origin."
  }
}

variable "access_gate_origin_verify_header_value" {
  description = "Deprecated and ignored since 2.83.0; removed in a later release. CloudFront no longer adds an origin verification header to the API origin, so no secret passes through this module or its state. The gate's authorizer admits proxied API requests on the CloudFront session cookie the API behavior already requires. A non-null value raises a check warning."
  type        = string
  default     = null
  sensitive   = true
  nullable    = true
}

variable "create_dns_records" {
  description = "Create Route 53 alias records for the hostnames in dns_records, in zone_id, using this module's aws provider. Leave false when the records live in a zone another account owns; see the README."
  type        = bool
  default     = false
}

variable "zone_id" {
  description = "Route 53 hosted zone that receives the alias records. Required when create_dns_records is true."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = !var.create_dns_records || var.zone_id != null
    error_message = "zone_id is required when create_dns_records is true."
  }
}

variable "dns_records" {
  description = "Hostnames to point at the distribution, keyed by a stable label that becomes the resource index, for example { www = \"www.example.com\", apex = \"example.com\" }. Labels rather than hostnames keep resource addresses identical between environments whose hostnames differ. Every hostname must also be in aliases."
  type        = map(string)
  default     = {}

  validation {
    condition     = !var.create_dns_records || length(var.dns_records) > 0
    error_message = "dns_records must name at least one hostname when create_dns_records is true."
  }

  validation {
    condition     = !var.create_dns_records || alltrue([for h in values(var.dns_records) : contains(var.aliases, h)])
    error_message = "Every hostname in dns_records must also be listed in aliases, otherwise CloudFront answers it with a 403."
  }

  validation {
    condition     = alltrue([for k in keys(var.dns_records) : can(regex("^[a-z0-9_-]+$", k))])
    error_message = "dns_records keys must be lowercase letters, digits, underscores and hyphens; they become resource index keys."
  }
}

variable "create_aaaa_records" {
  description = "Also create AAAA alias records for dns_records. Off by default because the adopting estates only have A records today; turning it on is a pure addition."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags applied to the bucket and the distribution, on top of any provider default_tags."
  type        = map(string)
  default     = {}
}

variable "distribution_tags" {
  description = "Extra tags for the distribution only, merged over tags. Lets an adopter reproduce a Name tag that exists on the distribution but not on the bucket."
  type        = map(string)
  default     = {}
}

variable "viewer_request_function" {
  description = "Build the viewer-request CloudFront Function in this module instead of taking one by ARN. canonical_host picks which hostname wins: apex redirects www.<domain> to <domain>, www redirects <domain> to www.<domain>, and none writes no redirect at all and leaves only the SPA URI rewrite. domain is the registrable domain without a www prefix. Null keeps today's behaviour, where the function is the caller's and arrives through viewer_request_function_arn. Setting both is refused. name defaults to <name>-uri-rewrite, which is what a product whose module name is <prefix>-frontend already calls its function; name is immutable on a CloudFront Function, so an adopter with a different existing name sets it here or gets a replacement. prerendered_paths, null by default, leaves the URI rewrite as it is: an extensionless path P becomes P/index.html and a missing object falls back to the shell through spa_fallback_error_codes. Set it, to the list of routes that have their own prerendered P/index.html such as [\"/pricing\"], and the function resolves SPA routes itself: a listed route becomes P/index.html and every other extensionless path becomes /index.html, so the distribution needs no error-code fallback. api_origin requires it whenever this function is built. redirect_marker, null by default, leaves the canonical host redirect a 301 cached for five minutes. Set it, for example to from_www, after switching canonical_host on a live site: the redirect becomes an uncached 302 and appends <marker>=1 to the query, so it lands on a URL that a browser's cached redirect from before the switch does not match."
  type = object({
    domain            = string
    canonical_host    = optional(string, "apex")
    name              = optional(string)
    comment           = optional(string)
    publish           = optional(bool, true)
    runtime           = optional(string, "cloudfront-js-2.0")
    prerendered_paths = optional(list(string))
    redirect_marker   = optional(string)
  })
  default  = null
  nullable = true

  validation {
    condition     = var.viewer_request_function == null || contains(["apex", "www", "none"], coalesce(try(var.viewer_request_function.canonical_host, null), "apex"))
    error_message = "viewer_request_function.canonical_host must be apex, www or none."
  }

  validation {
    condition     = var.viewer_request_function == null || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.viewer_request_function.domain))
    error_message = "viewer_request_function.domain must be a bare domain name."
  }

  validation {
    condition     = var.viewer_request_function == null || !startswith(var.viewer_request_function.domain, "www.")
    error_message = "viewer_request_function.domain is the registrable domain without a www prefix; canonical_host decides which side of it is canonical."
  }

  validation {
    condition = var.viewer_request_function == null ? true : var.viewer_request_function.prerendered_paths == null ? true : alltrue([
      for path in var.viewer_request_function.prerendered_paths : can(regex("^/[A-Za-z0-9._~/-]*[A-Za-z0-9_~-]$", path)) && !strcontains(path, "//")
    ])
    error_message = "viewer_request_function.prerendered_paths entries must be routes such as /pricing: a leading /, no trailing /, no //, no quote, query or fragment, and not / itself, which always serves the shell."
  }

  validation {
    condition     = var.viewer_request_function == null ? true : var.viewer_request_function.redirect_marker == null ? true : can(regex("^[a-z][a-z0-9_-]*$", var.viewer_request_function.redirect_marker))
    error_message = "viewer_request_function.redirect_marker must be a query parameter name of lowercase letters, digits, _ or -, starting with a letter."
  }

  validation {
    condition     = var.viewer_request_function == null ? true : var.viewer_request_function.redirect_marker == null ? true : var.viewer_request_function.canonical_host != "none"
    error_message = "viewer_request_function.redirect_marker needs a canonical_host of apex or www, because none writes no redirect to mark."
  }
}

variable "security_headers" {
  description = "The response headers policy this module builds and attaches to every S3 behavior, in both cache modes, when response_headers_policy_id is null. It sends Strict-Transport-Security (max-age hsts_max_age_seconds, includeSubDomains unless hsts_include_subdomains is false, preload only when hsts_preload is true), X-Content-Type-Options nosniff, X-Frame-Options DENY, Referrer-Policy strict-origin-when-cross-origin, and a Content-Security-Policy built from an SPA baseline: default-src, connect-src, script-src, base-uri and form-action 'self'; img-src and font-src 'self' data:; style-src 'self' 'unsafe-inline'; object-src and frame-ancestors 'none'. The lists under content_security_policy add sources to their directive, and frame_src, media_src and worker_src add that directive only when non-empty. content_security_policy.mode is report_only by default, which sends the policy as Content-Security-Policy-Report-Only so browsers log violations without blocking anything; enforce sends it as Content-Security-Policy; off sends neither. report_uri adds a report-uri directive. content_security_policy.style_src_unsafe_inline, true by default, keeps 'unsafe-inline' in style-src; set it to false once the product renders no <style> element and no style attribute in markup, so style-src is only 'self' plus style_src. It also sends a Permissions-Policy that denies accelerometer, bluetooth, camera, display-capture, geolocation, gyroscope, hid, idle-detection, magnetometer, microphone, midi, payment, serial, usb and xr-spatial-tracking to every origin; permissions_policy.features maps a feature to its allowlist and wins over that default, where an empty list denies the feature and each token is self, *, src or an https origin, which the module quotes, and permissions_policy.enabled = false sends no Permissions-Policy. cross_origin_opener_policy (same-origin by default; same-origin-allow-popups, noopener-allow-popups, unsafe-none, or off to send none) and cross_origin_resource_policy (same-origin by default; same-site, cross-origin, or off) set those headers. cross_origin_embedder_policy is off by default, because require-corp blocks every cross-origin image, font and script that does not send CORP or CORS headers; set require-corp or credentialless to opt in. remove_server_header, true by default, strips the origin's Server header. enabled = false builds no policy, which with a null response_headers_policy_id leaves the S3 behaviors with no response headers policy, as before 2.37. name defaults to <name>-security-headers and must be unique in the account."
  type = object({
    enabled                 = optional(bool, true)
    name                    = optional(string)
    hsts_max_age_seconds    = optional(number, 31536000)
    hsts_include_subdomains = optional(bool, true)
    hsts_preload            = optional(bool, false)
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
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["enforce", "report_only", "off"], var.security_headers.content_security_policy.mode)
    error_message = "security_headers.content_security_policy.mode must be enforce, report_only or off."
  }

  validation {
    condition     = var.security_headers.hsts_max_age_seconds >= 0 && floor(var.security_headers.hsts_max_age_seconds) == var.security_headers.hsts_max_age_seconds
    error_message = "security_headers.hsts_max_age_seconds must be a whole number of seconds, zero or more."
  }

  validation {
    condition     = !var.security_headers.hsts_preload || (var.security_headers.hsts_include_subdomains && var.security_headers.hsts_max_age_seconds >= 31536000)
    error_message = "security_headers.hsts_preload needs hsts_include_subdomains and an hsts_max_age_seconds of at least 31536000; the preload list refuses anything less."
  }

  validation {
    condition     = var.security_headers.name == null || can(regex("^[A-Za-z0-9_-]{1,128}$", var.security_headers.name))
    error_message = "security_headers.name must be 1 to 128 letters, digits, hyphens and underscores."
  }

  validation {
    condition = alltrue([
      for source in flatten([
        var.security_headers.content_security_policy.connect_src,
        var.security_headers.content_security_policy.img_src,
        var.security_headers.content_security_policy.script_src,
        var.security_headers.content_security_policy.style_src,
        var.security_headers.content_security_policy.font_src,
        var.security_headers.content_security_policy.frame_src,
        var.security_headers.content_security_policy.media_src,
        var.security_headers.content_security_policy.worker_src,
        var.security_headers.content_security_policy.form_action,
        compact([var.security_headers.content_security_policy.report_uri]),
      ]) : can(regex("^[^\\s;,]+$", source))
    ])
    error_message = "Every security_headers.content_security_policy source must be a single non-empty token with no whitespace, semicolon or comma, such as https://api.example.com or 'sha256-...'; a semicolon would start a new directive."
  }

  validation {
    condition     = contains(["same-origin", "same-origin-allow-popups", "noopener-allow-popups", "unsafe-none", "off"], var.security_headers.cross_origin_opener_policy)
    error_message = "security_headers.cross_origin_opener_policy must be same-origin, same-origin-allow-popups, noopener-allow-popups, unsafe-none or off."
  }

  validation {
    condition     = contains(["same-origin", "same-site", "cross-origin", "off"], var.security_headers.cross_origin_resource_policy)
    error_message = "security_headers.cross_origin_resource_policy must be same-origin, same-site, cross-origin or off."
  }

  validation {
    condition     = contains(["require-corp", "credentialless", "off"], var.security_headers.cross_origin_embedder_policy)
    error_message = "security_headers.cross_origin_embedder_policy must be require-corp, credentialless or off."
  }

  validation {
    condition = alltrue([
      for feature, allowlist in var.security_headers.permissions_policy.features :
      can(regex("^[a-z][a-z0-9-]*$", feature)) && alltrue([
        for token in allowlist :
        contains(["self", "*", "src"], token) || can(regex("^https://[A-Za-z0-9*.-]+(:[0-9]+)?$", token))
      ])
    ])
    error_message = "Each security_headers.permissions_policy.features key must be a lowercase feature name such as camera, and each allowlist token must be self, *, src or an https origin such as https://maps.example.com with no path."
  }
}
