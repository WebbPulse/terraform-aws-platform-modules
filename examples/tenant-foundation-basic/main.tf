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

resource "aws_dynamodb_table" "items" {
  name         = "example-staging-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }
}

resource "aws_s3_bucket" "exports" {
  bucket = "example-staging-exports"
}

module "tenant_foundation" {
  source = "../../modules/tenant-foundation"

  product     = "example"
  environment = "staging"

  service_role_names     = [aws_iam_role.api.name]
  key_service_role_names = [aws_iam_role.api.name]
  api_base_url           = "https://api.staging.example.com"

  tenant_access_role = {
    trusted_role_names = [aws_iam_role.api.name]
    table_arns         = [aws_dynamodb_table.items.arn]
    buckets = {
      exports = {
        bucket_arn = aws_s3_bucket.exports.arn
        org_prefix = "exports/v1/"
      }
    }
  }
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

output "tenant_access_role_arn" {
  description = "Role the API assumes, tagged with org_id, to reach one org's data."
  value       = module.tenant_foundation.tenant_access_role_arn
}
