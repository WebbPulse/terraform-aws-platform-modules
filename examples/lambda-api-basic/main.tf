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

variable "artifact_s3_bucket" {
  description = "s3-bucket output of the python-lambda-zip workflow, the environment's LAMBDA_ARTIFACT_BUCKET."
  type        = string
}

variable "artifact_s3_key" {
  description = "s3-key output of the python-lambda-zip workflow, lambda/<artifact-name>/<content-hash>.zip."
  type        = string
}

variable "artifact_s3_object_version" {
  description = "s3-object-version output of the python-lambda-zip workflow, empty on an unversioned bucket."
  type        = string
  default     = ""
}

variable "artifact_source_code_hash" {
  description = "source-code-hash output of the python-lambda-zip workflow."
  type        = string
}

locals {
  name = "example-production"
}

resource "aws_iam_role" "api" {
  name = "${local.name}-api"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_policy" "api_tables" {
  name = "${local.name}-api-tables"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query"]
      Resource = "arn:aws:dynamodb:us-west-2:123456789012:table/${local.name}-*"
    }]
  })
}

module "api_lambda" {
  source = "../../modules/lambda-api"

  function_name = "${local.name}-api"
  role_arn      = aws_iam_role.api.arn

  artifact = {
    s3_bucket         = var.artifact_s3_bucket
    s3_key            = var.artifact_s3_key
    s3_object_version = var.artifact_s3_object_version
    source_code_hash  = var.artifact_source_code_hash
  }

  policy_arns = {
    logs   = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    tables = aws_iam_policy.api_tables.arn
  }

  environment_variables = {
    APP_ENVIRONMENT    = "production"
    AWS_LWA_ASYNC_INIT = "true"
  }

  log_retention_days    = 30
  application_log_level = "INFO"

  worker = {
    function_name = "${local.name}-worker"
    handler       = "worker.sh"
    web_adapter   = true
    timeout       = 120
    environment_variables = {
      AWS_LWA_PASS_THROUGH_PATH = "/events"
    }
  }
}

module "api" {
  source = "../../modules/http-api"

  name = "${local.name}-api"

  integrations = {
    app = module.api_lambda.http_api_integration
  }

  default_integration = "app"
}

output "api_url" {
  description = "The execute-api URL, served by the live alias."
  value       = module.api.api_url
}

output "live_version" {
  description = "Version the live alias points at after this apply."
  value       = module.api_lambda.version
}

output "worker_alias_arn" {
  description = "Where a queue's event source mapping points."
  value       = module.api_lambda.worker_alias_arn
}
