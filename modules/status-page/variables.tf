variable "name" {
  description = "Base name for everything this module creates, for example omnissiah-production-status. It is the S3 bucket name, the prefix of the generator function, its role, the incidents table and the EventBridge rules, so it has to be a valid bucket name and short enough to leave room for those suffixes."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$", var.name))
    error_message = "name must be 3 to 40 characters of lowercase letters, digits and hyphens, starting and ending with a letter or digit: it becomes an S3 bucket name and the prefix of IAM role and EventBridge rule names, which cap at 64 characters."
  }
}

variable "title" {
  description = "Heading the generator renders at the top of the page, for example WebbPulse Terraform status. Reaches the handler as STATUS_PAGE_TITLE."
  type        = string

  validation {
    condition     = length(trimspace(var.title)) > 0 && length(var.title) <= 100
    error_message = "title must be 1 to 100 characters and not only whitespace."
  }
}

variable "components" {
  description = <<-EOT
    The components the page shows, keyed by a stable short key that becomes a resource index and the
    component's id in status.json. Each value is:

      name         display name, for example "Control API"
      description  optional one line shown under the name
      position     optional sort order on the page; components sort by position, then key
      alarm_arns   CloudWatch alarm ARNs in this account and region whose state drives the component:
                   any alarm in ALARM shows it degraded

    Each component gets its own EventBridge rule matching state changes of exactly its alarms. The
    whole map reaches the handler as the STATUS_PAGE_COMPONENTS JSON environment variable, which
    shares Lambda's 4 KB environment limit, so the encoded map is capped at 3,000 characters.
  EOT

  type = map(object({
    name        = string
    description = optional(string)
    position    = optional(number, 0)
    alarm_arns  = list(string)
  }))

  validation {
    condition     = length(var.components) > 0 && length(var.components) <= 49
    error_message = "components must name 1 to 49 components; a page with none has nothing to report, and the handler publishes every component in one DynamoDB transaction capped at 100 actions."
  }

  validation {
    condition     = alltrue([for key in keys(var.components) : can(regex("^[a-z0-9][a-z0-9-]{0,22}$", key))])
    error_message = "Every components key must be 1 to 23 lowercase letters, digits and hyphens, starting with a letter or digit; it becomes part of an EventBridge rule name."
  }

  validation {
    condition     = alltrue([for component in values(var.components) : length(component.alarm_arns) > 0])
    error_message = "Every component needs at least one alarm ARN; a component nothing can flip would show operational forever."
  }

  validation {
    condition = alltrue(flatten([
      for component in values(var.components) : [
        for arn in component.alarm_arns : can(regex("^arn:aws[a-z-]*:cloudwatch:[a-z0-9-]+:[0-9]{12}:alarm:.+$", arn))
      ]
    ]))
    error_message = "Every alarm_arns entry must be a CloudWatch alarm ARN, arn:aws:cloudwatch:<region>:<account>:alarm:<name>."
  }

  validation {
    condition     = alltrue([for component in values(var.components) : length(trimspace(component.name)) > 0])
    error_message = "Every component name must be non-empty."
  }

  validation {
    condition     = alltrue([for component in values(var.components) : floor(component.position) == component.position && component.position >= 0 && component.position < 1000000])
    error_message = "Every component position must be a whole number from 0 to 999999."
  }

  validation {
    condition     = length(jsonencode(var.components)) <= 3000
    error_message = "components encodes to more than 3,000 characters, which would push the generator past Lambda's 4 KB environment limit. Split the page or shorten descriptions."
  }
}

variable "domain" {
  description = "Hostname the page is served at, for example status.example.com. Null serves it from the CloudFront default hostname with the default certificate."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.domain == null || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", coalesce(var.domain, "x.y")))
    error_message = "domain must be a lowercase DNS hostname without a trailing dot."
  }
}

variable "acm_certificate_arn" {
  description = "ARN of a validated ACM certificate in us-east-1 covering domain. Required when domain is set and ignored when it is null. The certificate stays with the consumer, as it does for spa-frontend."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.acm_certificate_arn == null || can(regex("^arn:aws:acm:us-east-1:[0-9]{12}:certificate/", coalesce(var.acm_certificate_arn, "x")))
    error_message = "acm_certificate_arn must be an ACM certificate in us-east-1; CloudFront accepts certificates from no other region."
  }

  validation {
    condition     = var.domain == null || var.acm_certificate_arn != null
    error_message = "acm_certificate_arn is required when domain is set: CloudFront refuses alternate domain names on the default certificate."
  }
}

variable "create_dns_record" {
  description = "Create the Route 53 alias records for domain in zone_id with this module's aws provider. Leave false when the zone lives in another account and point the record at the distribution_domain_name and distribution_hosted_zone_id outputs there."
  type        = bool
  default     = false

  validation {
    condition     = !var.create_dns_record || var.domain != null
    error_message = "create_dns_record needs domain: there is no hostname to write a record for."
  }
}

variable "zone_id" {
  description = "Route 53 hosted zone that receives the alias records. Required when create_dns_record is true."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = !var.create_dns_record || var.zone_id != null
    error_message = "zone_id is required when create_dns_record is true."
  }
}

variable "price_class" {
  description = "CloudFront price class of the distribution."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be PriceClass_100, PriceClass_200 or PriceClass_All."
  }
}

variable "generator" {
  description = <<-EOT
    The generator Lambda's deployment artifact and runtime settings. The handler code lives in
    webbpulse-python; this module embeds none, and takes the artifact the way lambda-function does.

      code                   one of { filename, source_code_hash }, { s3_bucket, s3_key,
                             s3_object_version, source_code_hash } or { image_uri }. This is only the
                             seed package: later code changes are ignored so a pipeline that calls
                             UpdateFunctionCode is not undone by the next plan.
      package_type           Zip or Image. Image needs code.image_uri pinned by digest.
      runtime                Zip only, default python3.13. Ignored for Image.
      handler                Zip only, default webbpulse.status_page.handler.handler. Ignored for Image.
      image_config           Image only: command, entry_point and working_directory overrides.
      architectures          default ["arm64"].
      memory_size            MB, default 256.
      timeout                seconds, default 30.
      log_retention_days     default 14.
      tracing_mode           Active, PassThrough or null, default PassThrough.
      environment_variables  extra variables, merged under the STATUS_PAGE_* contract; a key starting
                             with STATUS_PAGE_ is refused.
      reserved_concurrency   null for none, the default, or 1 to run one render at a time. The handler
                             is order-safe at any concurrency; a reservation needs 10 unreserved
                             executions left in the account, which a newly vended account may lack.
  EOT

  type = object({
    code = object({
      filename          = optional(string)
      s3_bucket         = optional(string)
      s3_key            = optional(string)
      s3_object_version = optional(string)
      source_code_hash  = optional(string)
      image_uri         = optional(string)
    })
    package_type = optional(string, "Zip")
    runtime      = optional(string, "python3.13")
    handler      = optional(string, "webbpulse.status_page.handler.handler")
    image_config = optional(object({
      command           = optional(list(string))
      entry_point       = optional(list(string))
      working_directory = optional(string)
    }))
    architectures         = optional(list(string), ["arm64"])
    memory_size           = optional(number, 256)
    timeout               = optional(number, 30)
    log_retention_days    = optional(number, 14)
    tracing_mode          = optional(string, "PassThrough")
    environment_variables = optional(map(string), {})
    reserved_concurrency  = optional(number)
  })

  validation {
    condition     = var.generator.reserved_concurrency == null || try(var.generator.reserved_concurrency >= 1 && floor(var.generator.reserved_concurrency) == var.generator.reserved_concurrency, false)
    error_message = "generator.reserved_concurrency must be a whole number of 1 or more, or null for no reservation."
  }

  validation {
    condition     = contains(["Zip", "Image"], var.generator.package_type)
    error_message = "generator.package_type must be Zip or Image."
  }

  validation {
    condition     = var.generator.code.image_uri == null || can(regex("@sha256:[0-9a-f]{64}$", coalesce(var.generator.code.image_uri, "x")))
    error_message = "generator.code.image_uri must be pinned by digest, <repository>@sha256:<64 hex characters>; a tag can move under a running page."
  }

  validation {
    condition     = alltrue([for key in keys(var.generator.environment_variables) : !startswith(key, "STATUS_PAGE_")])
    error_message = "generator.environment_variables must not set a STATUS_PAGE_* key; those are the module's contract with the handler."
  }
}

variable "refresh_schedule_expression" {
  description = "EventBridge schedule that re-renders the page even when no alarm changes, which heals a missed event and ages out resolved incidents. Null creates no schedule. The default of one run an hour stays inside the Lambda free tier."
  type        = string
  default     = "rate(1 hour)"
  nullable    = true

  validation {
    condition     = var.refresh_schedule_expression == null || can(regex("^(rate|cron)\\(.+\\)$", coalesce(var.refresh_schedule_expression, "x")))
    error_message = "refresh_schedule_expression must be an EventBridge rate(...) or cron(...) expression, or null."
  }
}

variable "cache_max_age_seconds" {
  description = "Cache-Control max-age the handler writes on every object, which bounds how stale CloudFront and browsers can serve the page. Reaches the handler as STATUS_PAGE_CACHE_MAX_AGE_SECONDS."
  type        = number
  default     = 60

  validation {
    condition     = var.cache_max_age_seconds >= 0 && var.cache_max_age_seconds <= 300 && floor(var.cache_max_age_seconds) == var.cache_max_age_seconds
    error_message = "cache_max_age_seconds must be a whole number from 0 to 300, so a flipped component reaches readers within five minutes."
  }
}

variable "invalidate_on_change" {
  description = "Grant cloudfront:CreateInvalidation on the distribution and tell the handler, through STATUS_PAGE_INVALIDATE_ON_CHANGE, to invalidate the page when a status actually changes. Off by default: cache_max_age_seconds already bounds staleness, and invalidations beyond the first 1,000 paths a month are billed."
  type        = bool
  default     = false
}

variable "history_days" {
  description = "Days of component transitions and resolved incidents the page keeps, enforced by the table's TTL. Reaches the handler as STATUS_PAGE_HISTORY_DAYS."
  type        = number
  default     = 90

  validation {
    condition     = var.history_days >= 1 && var.history_days <= 3650 && floor(var.history_days) == var.history_days
    error_message = "history_days must be a whole number from 1 to 3650."
  }
}

variable "incidents_point_in_time_recovery" {
  description = "Continuous backups on the incidents table. Off by default because PITR is billed per GB; consumers usually pass var.environment == \"production\"."
  type        = bool
  default     = false
}

variable "incidents_deletion_protection" {
  description = "DynamoDB deletion protection on the incidents table. Consumers usually pass var.environment == \"production\"."
  type        = bool
  default     = false
}

variable "operator_endpoint_enabled" {
  description = "Create the generator's Lambda Function URL with AWS_IAM auth, the authenticated endpoint operators post incident notes to. Callers need the operator_policy_json grant and sign with SigV4. A Function URL costs nothing at rest."
  type        = bool
  default     = true
}

variable "generator_alarms" {
  description = "Errors and throttles alarms on the generator itself, built with api-alarms, publishing to a <name>-generator-alarms SNS topic with these email subscribers. Off by default, because each alarm is a billed CloudWatch metric."
  type = object({
    enabled             = optional(bool, false)
    notification_emails = optional(list(string), [])
  })
  default  = {}
  nullable = false
}

variable "content_security_policy_mode" {
  description = "How the distribution sends the Content-Security-Policy built by spa-frontend: enforce, report_only or off. The generator renders a self-contained page with no inline script, so enforce is the default."
  type        = string
  default     = "enforce"

  validation {
    condition     = contains(["enforce", "report_only", "off"], var.content_security_policy_mode)
    error_message = "content_security_policy_mode must be enforce, report_only or off."
  }
}

variable "tags" {
  description = "Tags applied to the bucket, distribution, function, table, rules and alarms, on top of any provider default_tags."
  type        = map(string)
  default     = {}
}
