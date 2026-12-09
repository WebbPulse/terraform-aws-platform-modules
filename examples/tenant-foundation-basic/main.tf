terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "api" {
  name               = "example-staging-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

module "tenant_foundation" {
  source = "../../modules/tenant-foundation"

  product     = "example"
  environment = "staging"

  service_role_names     = [aws_iam_role.api.name]
  key_service_role_names = [aws_iam_role.api.name]
  api_base_url           = "https://api.staging.example.com"
}

output "stripe_webhook_url" {
  description = "URL to register as the Stripe webhook endpoint."
  value       = module.tenant_foundation.stripe_webhook_url
}

output "stripe_webhook_secret_parameter_name" {
  description = "SSM parameter to put the Stripe signing secret into."
  value       = module.tenant_foundation.stripe_webhook_secret_parameter_name
}

output "pooled_key_arn" {
  description = "ARN of the pooled tenant key that wraps every org's KEK."
  value       = module.tenant_foundation.pooled_key_arn
}

output "key_store_table_name" {
  description = "Key-store table holding the wrapped KEK of each org."
  value       = module.tenant_foundation.key_store_table_name
}
