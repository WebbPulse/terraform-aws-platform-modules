variable "name" {
  description = "Prefix for every resource name, such as example-staging."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]{1,40}$", var.name))
    error_message = "name must be 1 to 40 lowercase letters, digits or hyphens."
  }
}

variable "bucket_name" {
  description = "Bucket whose signed downloads are limited."
  type        = string
}

variable "reader_role_arns" {
  description = "ARN of every role that can read objects in the bucket. A role left out can still serve signed links while downloads are paused."
  type        = list(string)

  validation {
    condition     = length(var.reader_role_arns) > 0 && alltrue([for arn in var.reader_role_arns : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/[^*?]+$", arn))])
    error_message = "reader_role_arns needs at least one full role ARN, without wildcards."
  }
}

variable "limits" {
  description = "Most that may be downloaded before signed links pause. Bytes count signed links only. Requests count every recorded read, refused ones and the application's own included, because each one is billed."
  type = object({
    bytes_per_5_minutes    = optional(number, 10000000000)
    bytes_per_day          = optional(number, 20000000000)
    requests_per_5_minutes = optional(number, 200000)
    requests_per_day       = optional(number, 200000)
  })
  default = {}

  validation {
    condition     = alltrue([for limit in values(var.limits) : limit > 0])
    error_message = "Every limit must be more than zero."
  }
}

variable "reopen_generation" {
  description = "Raise by one to reopen downloads after a pause. Each number works once and a lower number does nothing. Use a separate value for each environment."
  type        = number
  default     = 0

  validation {
    condition     = var.reopen_generation >= 0 && floor(var.reopen_generation) == var.reopen_generation
    error_message = "reopen_generation must be a whole number, zero or more."
  }
}

variable "log_retention_days" {
  description = "Days the records of downloads are kept. They hold IP addresses and object keys."
  type        = number
  default     = 7

  validation {
    condition     = var.log_retention_days >= 2 && var.log_retention_days <= 30 && floor(var.log_retention_days) == var.log_retention_days
    error_message = "log_retention_days must be a whole number from 2 to 30. A lost tally is rebuilt from the last day's records."
  }
}

variable "alarm_topic_arn" {
  description = "SNS topic that receives warnings, pauses, reopenings and alarms."
  type        = string
}

variable "tags" {
  description = "Tags for every resource that takes them."
  type        = map(string)
  default     = {}
}
