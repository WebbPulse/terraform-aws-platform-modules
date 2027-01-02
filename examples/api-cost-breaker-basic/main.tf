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

variable "alarm_topic_arn" {
  description = "The alarm topic api-alarms created."
  type        = string
}

module "breaker" {
  source = "../../modules/api-cost-breaker"

  name            = "example"
  api_id          = module.api.api_id
  alarm_topic_arn = var.alarm_topic_arn

  throttling_rate_limit  = 150
  throttling_burst_limit = 300
  monthly_request_limit  = 500000

  protected_routes = {
    "POST /webhooks" = {
      throttling_rate_limit  = 10
      throttling_burst_limit = 500
    }
  }
}

module "api" {
  source = "../../modules/http-api"

  name = "example"

  integrations = {
    api = { lambda_function_name = "example-api", lambda_invoke_arn = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-api/invocations" }
  }
  default_integration = "api"

  routes = {
    "POST /webhooks" = { integration = "api" }
  }

  throttling_rate_limit  = module.breaker.throttling_rate_limit
  throttling_burst_limit = module.breaker.throttling_burst_limit
  route_settings         = module.breaker.route_settings
}

output "breaker_function_name" {
  description = "Function that closes and reopens the API."
  value       = module.breaker.function_name
}
