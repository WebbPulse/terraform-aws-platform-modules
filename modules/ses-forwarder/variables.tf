variable "name" {
  description = "Prefix for the function, role, log group and routing parameter, for example webbpulse-mail."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]{1,50}$", var.name))
    error_message = "name must be 1 to 50 letters, digits or dashes."
  }
}

variable "mail_bucket_name" {
  description = "Bucket the SES receipt rule's S3 action writes raw messages to."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.mail_bucket_name))
    error_message = "mail_bucket_name must be a valid S3 bucket name."
  }
}

variable "mail_object_prefix" {
  description = "Object key prefix the S3 action writes under, the receipt rule's object_key_prefix. The function reads <prefix><SES message id> and is granted s3:GetObject on <prefix>* only."
  type        = string
  default     = ""

  validation {
    condition     = !startswith(var.mail_object_prefix, "/") && !strcontains(var.mail_object_prefix, "*")
    error_message = "mail_object_prefix must not start with a slash or contain a wildcard."
  }
}

variable "mail_bucket_kms_key_arn" {
  description = "KMS key the S3 action encrypts messages with, when it encrypts them. Grants kms:Decrypt on it; null grants nothing."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.mail_bucket_kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:", var.mail_bucket_kms_key_arn))
    error_message = "mail_bucket_kms_key_arn must be a KMS key ARN."
  }
}

variable "from_address" {
  description = "Verified address on the forwarding domain that every forward is sent from, for example forwarder@webbpulse.com."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s\"<>]+@[^@\\s\"<>]+\\.[^@\\s\"<>]+$", var.from_address))
    error_message = "from_address must be a single email address."
  }
}

variable "from_label" {
  description = "Label after the original sender's name in the forwarded From, as in \"Jane Doe via <label>\"."
  type        = string

  validation {
    condition     = length(trimspace(var.from_label)) > 0 && !can(regex("[\"\\\\\\r\\n<>]", var.from_label))
    error_message = "from_label must be non-empty and contain no quotes, backslashes, angle brackets or line breaks."
  }
}

variable "sending_identity" {
  description = "SES identity the forwards are sent as, a domain or an address. ses:SendRawEmail is granted on this identity only. Null uses the domain of from_address."
  type        = string
  default     = null
  nullable    = true
}

variable "default_destinations" {
  description = "Seed for the routing document's default: where mail for a recipient no route matches is forwarded, normally the operator inbox. Empty drops unmatched mail. Read once at create; the parameter is edited in place after that."
  type        = list(string)

  validation {
    condition     = alltrue([for address in var.default_destinations : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", address))])
    error_message = "default_destinations must be a list of email addresses."
  }
}

variable "routes" {
  description = "Seed for the routing document's routes: an address or an @domain catch-all to the list of destinations it forwards to. Read once at create; the parameter is edited in place after that."
  type        = map(list(string))
  default     = {}

  validation {
    condition     = alltrue([for key in keys(var.routes) : can(regex("^([^@\\s]+)?@[^@\\s]+\\.[^@\\s]+$", key))])
    error_message = "Each routes key must be an address (support@example.com) or a catch-all domain (@example.com)."
  }

  validation {
    condition     = alltrue(flatten([for destinations in values(var.routes) : [for address in destinations : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", address))]]))
    error_message = "Each routes value must be a list of email addresses."
  }
}

variable "routes_parameter_name" {
  description = "Name of the SSM parameter holding the routing document. Null is /<name>/forwarder/routes."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.routes_parameter_name == null || startswith(coalesce(var.routes_parameter_name, "/"), "/")
    error_message = "routes_parameter_name must start with a slash."
  }
}

variable "routes_cache_seconds" {
  description = "How long a warm function reuses the routing document before reading SSM again, so an edit takes effect within this many seconds."
  type        = number
  default     = 60

  validation {
    condition     = var.routes_cache_seconds >= 0 && var.routes_cache_seconds <= 3600 && floor(var.routes_cache_seconds) == var.routes_cache_seconds
    error_message = "routes_cache_seconds must be a whole number from 0 to 3600."
  }
}

variable "configuration_set_name" {
  description = "SES configuration set every forward is sent through, also granted on the role. Null sends with none."
  type        = string
  default     = null
  nullable    = true
}

variable "additional_send_resource_arns" {
  description = "Further SES resources the role may send against. A sandboxed account authorizes each recipient as an identity, so list the verified destination identities there until production access is granted."
  type        = list(string)
  default     = []
}

variable "max_message_bytes" {
  description = "Largest rewritten message forwarded whole; a larger one is replaced by a notice naming its S3 location. SES v2 accepts at most 40 MiB."
  type        = number
  default     = 41943040

  validation {
    condition     = var.max_message_bytes >= 1024 && var.max_message_bytes <= 41943040
    error_message = "max_message_bytes must be from 1024 to 41943040 (40 MiB, the SES v2 limit)."
  }
}

variable "trusted_sender_domains" {
  description = "From domains whose SES spam FAIL is excused when the message passes DMARC, so authenticated transactional mail such as vendor verification codes is forwarded. A subdomain of a listed domain matches. Virus and DMARC failures always drop. Empty excuses nothing."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for domain in var.trusted_sender_domains : can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", domain))])
    error_message = "trusted_sender_domains must hold lowercase domain names such as example.com, without a leading @ or dot."
  }
}

variable "store_only_addresses" {
  description = "Addresses whose mail is kept in the bucket and never forwarded, whatever the routing document says, such as product staging e2e inboxes that receive live invite tokens. A plus-addressed variant counts as the address, and a message to a store-only address and a routed one is forwarded for the routed one only. Managed by Terraform, unlike the routing document."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for address in var.store_only_addresses : can(regex("^[a-z0-9._-]+@([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", address))])
    error_message = "store_only_addresses must hold lowercase email addresses without a plus tag, such as flagvane-staging@webbpulse.com."
  }
}

variable "receipt_rule_arn" {
  description = "ARN of the receipt rule allowed to invoke the function. Null allows any receipt rule in this account."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.receipt_rule_arn == null || can(regex("^arn:aws[a-z-]*:ses:[a-z0-9-]+:[0-9]{12}:receipt-rule-set/[^:]+:receipt-rule/.+$", var.receipt_rule_arn))
    error_message = "receipt_rule_arn must be arn:aws:ses:<region>:<account>:receipt-rule-set/<set>:receipt-rule/<rule>."
  }
}

variable "memory_size" {
  description = "Function memory in MB. A 40 MiB message is held about three times over while it is rewritten and sent."
  type        = number
  default     = 512

  validation {
    condition     = var.memory_size >= 256 && var.memory_size <= 10240
    error_message = "memory_size must be from 256 to 10240."
  }
}

variable "timeout" {
  description = "Function timeout in seconds."
  type        = number
  default     = 60

  validation {
    condition     = var.timeout >= 10 && var.timeout <= 900
    error_message = "timeout must be from 10 to 900."
  }
}

variable "log_retention_days" {
  description = "Retention of the function's log group in days. 0 means never expire."
  type        = number
  default     = 30

  validation {
    condition = contains([
      0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096,
      1827, 2192, 2557, 2922, 3288, 3653,
    ], var.log_retention_days)
    error_message = "log_retention_days must be one of the values CloudWatch Logs accepts: 0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653."
  }
}

variable "tags" {
  description = "Tags for every taggable resource."
  type        = map(string)
  default     = {}
}
