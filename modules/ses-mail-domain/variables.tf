variable "domain" {
  description = "Domain verified as an SES domain identity with Easy DKIM, and the apex the SPF, DMARC and inbound MX records describe."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.domain))
    error_message = "domain must be a lowercase hostname such as example.com, with no trailing dot."
  }
}

variable "zone_id" {
  description = "Route 53 hosted zone for domain. Every record this module writes goes here, through the aws.records provider. Required unless record_mode is none."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.record_mode == "none" || var.zone_id != null
    error_message = "zone_id must be set unless record_mode is none: the records need somewhere to go."
  }
}

variable "record_mode" {
  description = "Which records the module writes through aws.records. all writes every record, for a zone the caller owns outright. dkim_only writes only the three Easy DKIM CNAMEs, for a zone whose owner takes the rest from the record outputs. none writes nothing."
  type        = string
  default     = "all"

  validation {
    condition     = contains(["all", "dkim_only", "none"], var.record_mode)
    error_message = "record_mode must be all, dkim_only or none."
  }
}

variable "mail_from_subdomain" {
  description = "Label of the custom MAIL FROM subdomain under domain, so mail gives mail.<domain>. SPF is checked against this name, which is what aligns it with DMARC."
  type        = string
  default     = "mail"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)*$", var.mail_from_subdomain))
    error_message = "mail_from_subdomain must be one or more lowercase DNS labels, such as mail or bounce.mail."
  }
}

variable "behavior_on_mx_failure" {
  description = "What SES does when the MAIL FROM MX record is missing, USE_DEFAULT_VALUE or REJECT_MESSAGE."
  type        = string
  default     = "USE_DEFAULT_VALUE"

  validation {
    condition     = contains(["USE_DEFAULT_VALUE", "REJECT_MESSAGE"], var.behavior_on_mx_failure)
    error_message = "behavior_on_mx_failure must be USE_DEFAULT_VALUE or REJECT_MESSAGE."
  }
}

variable "dkim_signing_key_length" {
  description = "Easy DKIM key length on the domain identity, RSA_1024_BIT or RSA_2048_BIT."
  type        = string
  default     = "RSA_2048_BIT"

  validation {
    condition     = contains(["RSA_1024_BIT", "RSA_2048_BIT"], var.dkim_signing_key_length)
    error_message = "dkim_signing_key_length must be RSA_1024_BIT or RSA_2048_BIT."
  }
}

variable "configuration_set_name" {
  description = "Existing SES v2 configuration set the identity sends through by default. Null attaches none."
  type        = string
  default     = null
  nullable    = true
}

variable "spf_includes" {
  description = "Extra SPF include domains kept in the apex SPF record next to amazonses.com, for a sender still in use during the transition, such as _spf.google.com."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for include in var.spf_includes : can(regex("^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?([.][A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)+$", include))])
    error_message = "Every spf_includes entry must be a bare domain such as _spf.google.com, without the include: prefix."
  }

  validation {
    condition     = !contains(var.spf_includes, "amazonses.com")
    error_message = "amazonses.com is always included; leave it out of spf_includes."
  }
}

variable "apex_txt_values" {
  description = "Other TXT values published at the apex alongside the SPF record, such as site verification tokens. Route 53 holds every apex TXT value in one record set, so a value missing here is deleted when record_mode is all."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for value in var.apex_txt_values : !startswith(value, "v=spf1")])
    error_message = "apex_txt_values must not carry an SPF record; the module builds it from spf_includes."
  }
}

variable "dmarc_policy" {
  description = "DMARC p= policy, none, quarantine or reject."
  type        = string
  default     = "none"

  validation {
    condition     = contains(["none", "quarantine", "reject"], var.dmarc_policy)
    error_message = "dmarc_policy must be none, quarantine or reject."
  }
}

variable "dmarc_rua_addresses" {
  description = "Addresses aggregate DMARC reports go to, as plain email addresses. Null sends them to dmarc@<domain>."
  type        = list(string)
  default     = null
  nullable    = true

  validation {
    condition     = var.dmarc_rua_addresses == null || try(length(var.dmarc_rua_addresses) > 0 && alltrue([for address in var.dmarc_rua_addresses : !startswith(address, "mailto:") && can(regex("^[^@:[:space:]]+@[^@[:space:]]+\\.[^@[:space:]]+$", address))]), false)
    error_message = "dmarc_rua_addresses must be null or a non-empty list of email addresses, without the mailto: prefix."
  }
}

variable "apex_mx_enabled" {
  description = "Publish the apex MX pointing at SES inbound in the provider's region. False stages every other record before the inbound cutover. In dkim_only mode it decides whether the MX appears in external_records."
  type        = bool
  default     = false
}

variable "record_ttl" {
  description = "TTL in seconds on every record the module describes."
  type        = number
  default     = 300

  validation {
    condition     = var.record_ttl >= 0 && var.record_ttl <= 2147483647
    error_message = "record_ttl must be between 0 and 2147483647 seconds."
  }
}

variable "allow_overwrite" {
  description = "Let Terraform take over a record set that already exists in the zone instead of failing on it."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags on the domain identity. Route 53 records take no tags."
  type        = map(string)
  default     = {}
}
