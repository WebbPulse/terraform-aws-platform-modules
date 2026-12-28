variable "product" {
  description = "Short product key, for example \"tf\" or \"flag\". It is the first part of every resource name and of the default parameter path /<product>/<environment>/. Lowercase letters and digits only, so <product>-<environment> never names two different pairs."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,23}$", var.product))
    error_message = "product must be 2 to 24 lowercase letters and digits, starting with a letter, with no hyphen, so <product>-<environment> cannot collide across products."
  }
}

variable "environment" {
  description = "Environment key, for example \"staging\" or \"prod\". It is the second part of every resource name and of the default parameter path. Lowercase letters and digits only, for the same reason as product."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,15}$", var.environment))
    error_message = "environment must be 2 to 16 lowercase letters and digits, starting with a letter, with no hyphen."
  }
}

variable "service_role_names" {
  description = <<-EOT
    Names of the roles that read the Stripe webhook signing secret, usually the product API's Lambda
    execution role, which serves POST /billing/stripe/webhook. The module attaches its reader policy
    to each, by position, so append new names at the end. Empty attaches nothing; the policy is still
    created and its ARN is an output.
  EOT

  type    = list(string)
  default = []

  validation {
    condition     = alltrue([for name in var.service_role_names : can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", name))])
    error_message = "Every service_role_names entry must be an IAM role name, 1 to 64 characters, not an ARN."
  }

  validation {
    condition     = var.stripe_webhook_enabled || length(var.service_role_names) == 0
    error_message = "service_role_names only names readers of the Stripe webhook secret, so it must be empty when stripe_webhook_enabled is false."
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
  description = "Name of the SSM parameter holding the Stripe webhook signing secret. Null names it /<product>/<environment>/stripe/webhook-signing-secret. Since 2.83.0 the module does not create the parameter, so the signing secret never enters Terraform state: the consumer creates it as a standard-tier SecureString under the AWS managed aws/ssm key and puts the whsec_ value in it out of band from 1Password. The module only grants the readers GetParameter on it."
  type        = string
  default     = null

  validation {
    condition     = var.stripe_webhook_secret_parameter_name == null || can(regex("^/[A-Za-z0-9_./-]{1,1000}[A-Za-z0-9_.-]$", coalesce(var.stripe_webhook_secret_parameter_name, "/x/y")))
    error_message = "stripe_webhook_secret_parameter_name must be a hierarchical SSM name starting with /, not ending with /, or null for the default."
  }

  validation {
    condition     = var.stripe_webhook_enabled || var.stripe_webhook_secret_parameter_name == null
    error_message = "stripe_webhook_secret_parameter_name names the parameter the reader policy grants, which exists only when stripe_webhook_enabled is true, so it must be null when stripe_webhook_enabled is false."
  }
}

variable "stripe_webhook_enabled" {
  description = "Whether the module creates the reader policy for the Stripe webhook signing secret and its attachments. False creates neither, for a product with no Stripe webhook or one whose secret lives elsewhere, and turns every stripe_webhook_* output to null; service_role_names and stripe_webhook_secret_parameter_name must then be left unset. The signing secret parameter itself is the consumer's since 2.83.0 and is never touched by this switch."
  type        = bool
  default     = true
  nullable    = false
}

variable "tags" {
  description = "Tags on every resource the module creates."
  type        = map(string)
  default     = {}
}

variable "key_service_role_names" {
  description = <<-EOT
    Names of the product service roles that create an org's KEK at org creation, unwrap it, and
    delete it to shred the org. The module attaches its key-service policy to each, by position, so
    append new names at the end. The policy grants kms:GenerateDataKeyWithoutPlaintext and
    kms:Decrypt on the one pooled key under encryption context product = <product> with an org_id,
    kms:RotateKeyOnDemand on that key, and PutItem, GetItem, Query and DeleteItem on the key store.
    It never grants key creation, aliases or key deletion.
  EOT

  type    = list(string)
  default = []

  validation {
    condition     = alltrue([for name in var.key_service_role_names : can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", name))])
    error_message = "Every key_service_role_names entry must be an IAM role name, 1 to 64 characters, not an ARN."
  }
}

variable "tenant_access_role" {
  description = <<-EOT
    The tenant-access role, <product>-<environment>-tenant-access, whose every grant is confined to
    the org in its session tag org_id. Null, the default, creates no role.

    - trusted_role_names: names of the roles in this account that may assume it. Naming a role here
      is the whole grant; it needs no sts policy of its own. Each must pass org_id, a 26 character
      ULID, and no other session tag.
    - table_arns: DynamoDB tables whose partition key, and every index partition key, leads with
      "<org_id>#". Leave out any table keyed another way: the role is denied all of its items. The
      key store is always granted, read only, and must not be listed.
    - buckets: S3 buckets holding per-org objects, by any label. org_prefix is what comes before
      "<org_id>/" in the key. pooled_key_encrypted is for a bucket using SSE-KMS with the pooled key
      and an S3 Bucket Key.
    - read_only: drops the item and object writes.
  EOT

  type = object({
    trusted_role_names = list(string)
    table_arns         = optional(list(string), [])
    buckets = optional(map(object({
      bucket_arn           = string
      org_prefix           = optional(string, "orgs/")
      pooled_key_encrypted = optional(bool, false)
    })), {})
    read_only = optional(bool, false)
  })
  default = null

  validation {
    condition     = var.tenant_access_role == null || length(try(var.tenant_access_role.trusted_role_names, [])) > 0
    error_message = "tenant_access_role.trusted_role_names must name at least one role."
  }

  validation {
    condition     = alltrue([for name in try(var.tenant_access_role.trusted_role_names, []) : can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", name))])
    error_message = "Every tenant_access_role.trusted_role_names entry must be an IAM role name, 1 to 64 characters, not an ARN."
  }

  validation {
    condition     = alltrue([for arn in try(var.tenant_access_role.table_arns, []) : can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]+$", arn))])
    error_message = "Every tenant_access_role.table_arns entry must be one DynamoDB table ARN, with no wildcard and no index."
  }

  validation {
    condition     = alltrue([for arn in try(var.tenant_access_role.table_arns, []) : arn != local.key_store_table_arn])
    error_message = "tenant_access_role.table_arns must not list the key store: the role already reads its own org's KEKs and must never write them."
  }

  validation {
    condition     = alltrue([for bucket in try(var.tenant_access_role.buckets, {}) : can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", bucket.bucket_arn))])
    error_message = "Every tenant_access_role.buckets bucket_arn must be one S3 bucket ARN, with no wildcard and no key."
  }

  validation {
    condition     = alltrue([for bucket in try(var.tenant_access_role.buckets, {}) : can(regex("^([A-Za-z0-9_.=-]+/)+$", bucket.org_prefix))])
    error_message = "Every tenant_access_role.buckets org_prefix must be a literal key prefix ending with / and not starting with one, for example \"orgs/\" or \"snapshots/v1/\"."
  }
}
