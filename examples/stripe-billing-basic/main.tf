terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
    stripe = {
      source  = "stripe/stripe"
      version = "0.4.0"
    }
  }
}

variable "stripe_api_key" {
  description = "The product's Terraform restricted key for this environment, a test-mode key for staging. Set it as a sensitive workspace variable from 1Password through stdin; never commit it."
  type        = string
  sensitive   = true
  ephemeral   = true
}

provider "aws" {
  region = "us-west-2"
}

provider "stripe" {
  api_key = var.stripe_api_key
}

module "tenant_foundation" {
  source = "../../modules/tenant-foundation"

  product      = "flag"
  environment  = "staging"
  api_base_url = "https://api.staging.example.com"
}

module "stripe_billing" {
  source = "../../modules/stripe-billing"

  product           = "flag"
  environment       = "staging"
  stripe_account_id = "acct_1UkxmoI383NKypyv"
  live_mode         = false

  stripe_webhook_url                   = module.tenant_foundation.stripe_webhook_url
  stripe_webhook_secret_parameter_name = module.tenant_foundation.stripe_webhook_secret_parameter_name

  products = {
    pro = {
      name               = "Flagvane Pro"
      tax_code           = "txcd_10103001"
      marketing_features = ["Unlimited flags", "Experiments"]
    }
  }

  meters = {
    evaluations = {
      display_name = "Flag evaluations"
      event_name   = "flag_evaluations"
    }
  }

  prices = {
    pro_monthly = {
      product     = "pro"
      unit_amount = 1500
      lookup_key  = "pro_monthly"
      recurring   = { interval = "month" }
    }
    pro_seats = {
      product    = "pro"
      lookup_key = "pro_seats"
      tiers_mode = "graduated"
      tiers = [
        { up_to = "5", unit_amount = 0 },
        { up_to = "inf", unit_amount = 800 },
      ]
      recurring = { interval = "month" }
    }
    evaluations = {
      product             = "pro"
      lookup_key          = "evaluations"
      unit_amount_decimal = "0.05"
      recurring           = { interval = "month", meter = "evaluations" }
    }
  }

  portal = {
    headline             = "Manage your Flagvane subscription"
    privacy_policy_url   = "https://flagvane.example.com/privacy"
    terms_of_service_url = "https://flagvane.example.com/terms"
    default_return_url   = "https://app.staging.example.com/settings/billing"
  }
}

output "price_lookup_keys" {
  description = "Lookup keys the app resolves prices by."
  value       = module.stripe_billing.price_lookup_keys
}

output "webhook_endpoint_id" {
  description = "Id of the Stripe webhook endpoint."
  value       = module.stripe_billing.webhook_endpoint_id
}

output "portal_configuration_id" {
  description = "Portal configuration to pass when creating portal sessions."
  value       = module.stripe_billing.portal_configuration_id
}
