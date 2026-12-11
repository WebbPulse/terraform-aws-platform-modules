variable "enabled" {
  description = "Issue the certificate and its validation records. False plans nothing at all, for an environment that serves no custom domain."
  type        = bool
  default     = true
}

variable "domain_name" {
  description = "Primary domain the certificate is issued for. It is the certificate's common name and, with subject_alternative_names, decides how many validation records ACM asks for."
  type        = string

  validation {
    condition     = can(regex("^[*][.]", var.domain_name)) || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.domain_name))
    error_message = "domain_name must be a lowercase hostname such as example.com or api.example.com, optionally a wildcard such as *.example.com."
  }
}

variable "subject_alternative_names" {
  description = "Extra domains the certificate also covers. An apex and its wildcard share one validation CNAME but still count as two covered domains, so each gets its own record resource."
  type        = list(string)
  default     = []
}

variable "zone_id" {
  description = "Route 53 hosted zone the DNS validation records are written into, through the aws.records provider. Every domain that gets a record, all covered domains unless validation_record_domains narrows them, must validate inside this one zone. May be null only when the module writes no record."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = !var.enabled || var.zone_id != null || try(length(var.validation_record_domains) == 0, false)
    error_message = "zone_id must be set when enabled is true and any validation record will be written: DNS validation cannot complete without somewhere to write the validation records. Set validation_record_domains = [] to write none."
  }
}

variable "validation_record_domains" {
  description = "Covered domains whose validation record this module writes into zone_id. Null, the default, writes a record for every covered domain. A list writes records only for those names and leaves the rest, such as tenant custom domains in zones the caller does not own, to be validated elsewhere from the unvalidated_domain_validation_options output. Each entry must be domain_name or one of subject_alternative_names."
  type        = list(string)
  default     = null
  nullable    = true

  validation {
    condition     = alltrue([for d in(var.validation_record_domains == null ? [] : var.validation_record_domains) : contains(concat([var.domain_name], var.subject_alternative_names), d)])
    error_message = "Every validation_record_domains entry must be domain_name or one of subject_alternative_names: ACM asks for a record only for the names the certificate covers."
  }

  validation {
    condition     = var.validation_record_domains == null ? true : length(distinct(var.validation_record_domains)) == length(var.validation_record_domains)
    error_message = "validation_record_domains must not repeat a name."
  }
}

variable "wait_for_validation" {
  description = "Create the aws_acm_certificate_validation resource that holds the apply until ACM issues the certificate. False skips it, for a certificate whose names may validate long after the apply, such as one issued only so ACM hands out validation CNAMEs for tenants to publish. certificate_arn is then the certificate's own arn, which may not be issued yet."
  type        = bool
  default     = true
  nullable    = false
}

variable "validation_record_ttl" {
  description = "TTL in seconds on each DNS validation record. Short is right here, the record is written once and read by ACM shortly after."
  type        = number
  default     = 60

  validation {
    condition     = var.validation_record_ttl >= 0 && var.validation_record_ttl <= 2147483647
    error_message = "validation_record_ttl must be between 0 and 2147483647 seconds."
  }
}

variable "allow_overwrite" {
  description = "Let Terraform take over a validation record that already exists in the zone. True matches how a certificate covering an apex and its wildcard writes the same record twice."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags for the certificate, merged on top of the provider's default_tags. The validation records are Route 53 records and take no tags."
  type        = map(string)
  default     = {}
}
