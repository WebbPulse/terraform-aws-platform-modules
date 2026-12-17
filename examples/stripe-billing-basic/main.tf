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

provider "aws" {
  region = "us-west-2"
}

data "aws_caller_identity" "current" {}

ephemeral "aws_ssm_parameter" "stripe_terraform_key" {
  arn             = "arn:aws:ssm:us-west-2:${data.aws_caller_identity.current.account_id}:parameter/flag/stripe/terraform-api-key"
  with_decryption = true
}

provider "stripe" {
  api_key = ephemeral.aws_ssm_parameter.stripe_terraform_key.value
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
    plan_switching = {
      enabled             = true
      products            = ["pro"]
      adjustable_quantity = { enabled = false }
    }
  }
}

output "price_lookup_keys" {
  description = "Lookup keys the app resolves prices by."
  value       = module.stripe_billing.price_lookup_keys
}

output "portal_configuration_id" {
  description = "Portal configuration to pass when creating portal sessions."
  value       = module.stripe_billing.portal_configuration_id
}
