variable "product" {
  description = "Short product key, for example \"tf\" or \"flag\". It is the value of the webbpulse:product tag on every per-org KMS key, the first half of the alias prefix alias/<product>-<environment>/org/, and the first part of every resource name. Lowercase letters and digits only: a hyphen would let two product and environment pairs share an alias prefix, which is the fence between products."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,23}$", var.product))
    error_message = "product must be 2 to 24 lowercase letters and digits, starting with a letter, with no hyphen, so alias/<product>-<environment>/org/ cannot collide across products."
  }
}

variable "environment" {
  description = "Environment key, for example \"staging\" or \"prod\". It is the second half of the alias prefix alias/<product>-<environment>/org/ and the second part of every resource name. Lowercase letters and digits only, for the same reason as product."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,15}$", var.environment))
    error_message = "environment must be 2 to 16 lowercase letters and digits, starting with a letter, with no hyphen."
  }
}

variable "service_role_names" {
  description = <<-EOT
    Names of the roles that create, alias, rotate and shred per-org KMS keys and read the Stripe
    webhook signing secret: the webhook handler and any provisioning or deletion worker. The module
    attaches its service policy to each, by position, so append new names at the end. Empty attaches
    nothing; the policy is still created and its ARN is an output.
  EOT

  type    = list(string)
  default = []

  validation {
    condition     = alltrue([for name in var.service_role_names : can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", name))])
    error_message = "Every service_role_names entry must be an IAM role name, 1 to 64 characters, not an ARN."
  }
}

variable "tenant_access_trusted_role_arns" {
  description = <<-EOT
    Role ARNs allowed to assume the tenant-access role, usually the product API's Lambda execution
    role. The trust policy requires each assume to carry exactly one session tag, org_id, holding a
    26 character ULID, and every grant on the tenant-access role is fenced by that tag. These roles
    must be in this account, and their own policies need no extra grant because the trust policy
    names them directly.
  EOT

  type = list(string)

  validation {
    condition     = length(var.tenant_access_trusted_role_arns) > 0
    error_message = "tenant_access_trusted_role_arns must name at least one role, or nothing can assume the tenant-access role."
  }

  validation {
    condition     = alltrue([for arn in var.tenant_access_trusted_role_arns : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", arn))])
    error_message = "Every tenant_access_trusted_role_arns entry must be an IAM role ARN. An assumed-role session ARN is not a valid trust principal."
  }
}

variable "org_scoped_table_arns" {
  description = "ARNs of the org-scoped DynamoDB tables, whose every partition key, GSI partition keys included, leads with <org_id>#. The tenant-access role may read and write items in them, and query their indexes, only where every leading key matches the session's org_id tag. Never list the directory table here: it is keyed by ORG#, SLUG# and USER# and belongs to the service role alone."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for arn in var.org_scoped_table_arns : can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]{3,255}$", arn))])
    error_message = "Every org_scoped_table_arns entry must be an unqualified DynamoDB table ARN, without /index or /stream."
  }
}

variable "org_bucket_arns" {
  description = "ARNs of the S3 buckets holding org data under orgs/<org_id>/. The tenant-access role may get, put and delete objects, and list keys, only under the prefix that matches the session's org_id tag."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for arn in var.org_bucket_arns : can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", arn))])
    error_message = "Every org_bucket_arns entry must be a bucket ARN, arn:aws:s3:::<bucket>, with no object path."
  }
}

variable "tenant_access_max_session_duration" {
  description = "Longest session the tenant-access role issues, in seconds, 3600 to 43200. The API caches one session per org per warm Lambda, so an hour is enough and keeps a leaked session short."
  type        = number
  default     = 3600

  validation {
    condition     = var.tenant_access_max_session_duration >= 3600 && var.tenant_access_max_session_duration <= 43200 && floor(var.tenant_access_max_session_duration) == var.tenant_access_max_session_duration
    error_message = "tenant_access_max_session_duration must be a whole number of seconds from 3600 to 43200."
  }
}

variable "api_base_url" {
  description = "Base URL of the product API that serves POST /billing/stripe/webhook, for example \"https://api.staging.example.com\" or a Lambda function URL, without a trailing slash. It only feeds the stripe_webhook_url output, which is what the Stripe webhook endpoint is registered against. Null leaves that output null."
  type        = string
  default     = null

  validation {
    condition     = var.api_base_url == null || can(regex("^https://[^\\s/]+(/[^\\s]*[^/\\s])?$", coalesce(var.api_base_url, "https://x")))
    error_message = "api_base_url must be an https URL without a trailing slash, or null."
  }
}

variable "stripe_webhook_secret_parameter_name" {
  description = "Name of the SSM parameter holding the Stripe webhook signing secret. Null names it /<product>/<environment>/stripe/webhook-signing-secret. Terraform creates it as a standard-tier SecureString under the AWS managed aws/ssm key, seeds a placeholder once and never reads or writes the value again; the real whsec_ value is put out of band from 1Password."
  type        = string
  default     = null

  validation {
    condition     = var.stripe_webhook_secret_parameter_name == null || can(regex("^/[A-Za-z0-9_./-]{1,1010}[A-Za-z0-9_.-]$", coalesce(var.stripe_webhook_secret_parameter_name, "/x/y")))
    error_message = "stripe_webhook_secret_parameter_name must be a hierarchical SSM name starting with /, not ending with /, or null for the default."
  }
}

variable "metering" {
  description = <<-EOT
    The two metering Lambdas EventBridge Scheduler invokes. Null, the default, creates no schedules
    and no scheduler role, for a product with no metered prices.

    - `reporter_function_arn`: the hourly usage reporter, which sends one Stripe meter event per org,
      meter and hour.
    - `reconciler_function_arn`: the daily reconciliation, which compares ledger totals with Stripe
      and alarms on drift.
    - `report_schedule_expression`: when the reporter runs, in UTC. The default runs five minutes past
      each hour so the window it reports has closed.
    - `reconcile_schedule_expression`: when the reconciliation runs, in UTC.

    Each ARN may be unqualified or name a version or alias.
  EOT

  type = object({
    reporter_function_arn         = string
    reconciler_function_arn       = string
    report_schedule_expression    = optional(string, "cron(5 * * * ? *)")
    reconcile_schedule_expression = optional(string, "cron(30 3 * * ? *)")
  })
  default = null

  validation {
    condition = var.metering == null || alltrue([
      for arn in compact([try(var.metering.reporter_function_arn, ""), try(var.metering.reconciler_function_arn, "")]) :
      can(regex("^arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9_-]{1,64}(:[A-Za-z0-9_$-]{1,128})?$", arn))
    ])
    error_message = "metering.reporter_function_arn and metering.reconciler_function_arn must be Lambda function ARNs, optionally qualified with a version or alias."
  }

  validation {
    condition = var.metering == null || alltrue([
      for expression in compact([try(var.metering.report_schedule_expression, ""), try(var.metering.reconcile_schedule_expression, "")]) :
      can(regex("^(cron|rate)\\(.+\\)$", expression))
    ])
    error_message = "metering schedule expressions must be cron(...) or rate(...) expressions."
  }
}

variable "tags" {
  description = "Tags on every resource the module creates. They are not the per-org KMS key tags, which the service role sets at runtime."
  type        = map(string)
  default     = {}
}
