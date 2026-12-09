terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

variable "personal_inbox" {
  description = "Where mail for any address without its own route ends up."
  type        = string
}

module "forwarder" {
  source = "../../modules/ses-forwarder"

  name               = "example-mail"
  mail_bucket_name   = "example-mail-inbound"
  mail_object_prefix = "inbound/"

  from_address = "forwarder@example.com"
  from_label   = "example"

  default_destinations = [var.personal_inbox]
  routes = {
    "billing@example.com" = [var.personal_inbox, "accounts@example.net"]
  }

  receipt_rule_arn = "arn:aws:ses:us-west-2:123456789012:receipt-rule-set/inbound:receipt-rule/example-com"
}

output "function_arn" {
  description = "For the receipt rule's Lambda action."
  value       = module.forwarder.function_arn
}

output "routes_parameter_name" {
  description = "Edit this parameter to add or change routes."
  value       = module.forwarder.routes_parameter_name
}
