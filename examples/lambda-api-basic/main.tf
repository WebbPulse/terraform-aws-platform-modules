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

  name = local.name

  artifact = {
    s3_bucket         = var.artifact_s3_bucket
    s3_key            = var.artifact_s3_key
    s3_object_version = var.artifact_s3_object_version
    source_code_hash  = var.artifact_source_code_hash
  }

  api_role = {
    additional_policy_arns = {
      tables = aws_iam_policy.api_tables.arn
    }
  }

  environment_variables = {
    APP_ENVIRONMENT    = "production"
    AWS_LWA_ASYNC_INIT = "true"
  }

  log_retention_days    = 30
  application_log_level = "INFO"

  lambda_permission_statement_id = "AllowHttpApiInvokeLive"

  workers = {
    events = {
      handler                        = "worker.sh"
      web_adapter                    = true
      timeout                        = 120
      sqs_visibility_timeout_seconds = 720
      environment_variables = {
        AWS_LWA_PASS_THROUGH_PATH = "/events"
      }
    }
    export = {
      handler                = "app.export.handler"
      timeout                = 900
      ephemeral_storage_size = 2048
      extra_aliases          = ["orders-stream"]
    }
  }
}

resource "aws_sqs_queue" "events" {
  name                       = "${local.name}-events"
  visibility_timeout_seconds = 720
}

resource "aws_iam_role_policy" "worker_queue" {
  name = "consume-events"
  role = module.api_lambda.worker_role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
      Resource = aws_sqs_queue.events.arn
    }]
  })
}

resource "aws_lambda_event_source_mapping" "events" {
  event_source_arn = aws_sqs_queue.events.arn
  function_name    = module.api_lambda.workers["events"].alias_arn

  scaling_config {
    maximum_concurrency = 5
  }

  depends_on = [aws_iam_role_policy.worker_queue]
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

output "deploy_targets" {
  description = "Function name to the aliases the deploy job moves."
  value       = module.api_lambda.deploy_targets
}

output "deploy_policy_json" {
  description = "Attach to the deploy job's role in the plane that owns it."
  value       = module.api_lambda.deploy_policy_json
}
