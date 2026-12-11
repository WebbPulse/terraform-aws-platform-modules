terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

variable "environment" {
  description = "production or staging"
  type        = string
  default     = "staging"
}

locals {
  project = "example"
  prefix  = "${local.project}-${var.environment}"

  common_tags = {
    Project     = local.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

provider "aws" {
  region = "us-west-2"

  default_tags {
    tags = local.common_tags
  }
}

module "app_baseline" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/app-baseline"
  version = "2.57.0"

  name                = local.prefix
  notification_emails = ["alerts@example.com"]

  resource_group_description = "All Example managed resources"
  resource_group_tag_filters = {
    Project = [local.project]
  }

  budgets = {
    "monthly-warn"     = { limit_amount = var.environment == "production" ? "30" : "10" }
    "monthly-critical" = { limit_amount = var.environment == "production" ? "60" : "25" }
  }
}

output "resource_group_arn" {
  description = "Console link target for the project's resource group."
  value       = module.app_baseline.resource_group_arn
}

output "budget_names" {
  description = "The budget names AWS stores."
  value       = module.app_baseline.budget_names
}
