terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

variable "staging_access_gate" {
  description = "Turn the sign-in wall on. False reproduces a plain public staging site."
  type        = bool
  default     = true
}

variable "staging_access_users" {
  description = "Email addresses allowed through the gate."
  type        = list(string)
  default     = ["someone@example.com"]
}

variable "acm_certificate_arn" {
  description = "Validated us-east-1 certificate covering the site host."
  type        = string
  default     = "arn:aws:acm:us-east-1:111111111111:certificate/00000000-0000-0000-0000-000000000000"
}

variable "api_certificate_arn" {
  description = "Validated regional certificate covering the API host."
  type        = string
  default     = "arn:aws:acm:us-west-2:111111111111:certificate/00000000-0000-0000-0000-000000000000"
}

variable "zone_id" {
  description = "Route 53 zone holding the staging hostnames."
  type        = string
  default     = "Z0000000000000000000"
}

locals {
  prefix               = "example-staging"
  domain               = "staging.example.com"
  api_host             = "api.${local.domain}"
  staging_gate_enabled = var.staging_access_gate
}

resource "aws_lambda_function" "api" {
  function_name = "${local.prefix}-api"
  role          = "arn:aws:iam::111111111111:role/${local.prefix}-api"
  package_type  = "Image"
  image_uri     = "111111111111.dkr.ecr.us-west-2.amazonaws.com/${local.prefix}-api@sha256:0000000000000000000000000000000000000000000000000000000000000000"
}

module "staging_access_gate" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/staging-access-gate"
  version = "2.57.0"

  count = local.staging_gate_enabled ? 1 : 0

  name           = local.prefix
  cookie_domain  = local.domain
  site_host      = local.domain
  allowed_emails = var.staging_access_users

  http_api_id               = module.api.api_id
  viewer_request_handler_js = module.frontend.viewer_request_handler_js
}

module "api" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api"
  version = "2.57.0"

  name = "${local.prefix}-api"

  integrations = {
    api = {
      lambda_function_name = aws_lambda_function.api.function_name
      lambda_invoke_arn    = aws_lambda_function.api.invoke_arn
    }
  }

  default_integration = "api"

  cors_configuration = {
    allow_credentials = true
    allow_headers     = ["Content-Type"]
    allow_methods     = ["GET", "POST"]
    allow_origins     = [module.frontend.frontend_url]
  }

  domain_name     = local.api_host
  certificate_arn = var.api_certificate_arn
  zone_id         = var.zone_id

  disable_execute_api_endpoint = local.staging_gate_enabled
  authorizer_id                = local.staging_gate_enabled ? module.staging_access_gate[0].http_api_authorizer_id : null
}

module "frontend" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/spa-frontend"
  version = "2.57.0"

  name = "${local.prefix}-frontend"

  aliases             = [local.domain]
  acm_certificate_arn = var.acm_certificate_arn

  viewer_request_function = {
    domain         = local.domain
    canonical_host = "none"
  }

  access_gate                            = local.staging_gate_enabled ? module.staging_access_gate[0].spa_frontend_access_gate : null
  access_gate_origin_verify_header_value = local.staging_gate_enabled ? module.staging_access_gate[0].origin_verify_header_value : null

  create_dns_records = true
  zone_id            = var.zone_id
  dns_records = {
    apex = local.domain
  }
}

module "deploy_role" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/github-actions-role"
  version = "2.57.0"

  role_name = "${local.prefix}-github-actions-deploy"
  subjects  = ["repo:WebbPulse/example:environment:staging"]

  policy_statements = concat([
    {
      sid       = "PublishFrontend"
      actions   = ["s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
      resources = [module.frontend.bucket_arn, "${module.frontend.bucket_arn}/*"]
    },
  ], local.staging_gate_enabled ? module.staging_access_gate[0].ci_reader_policy_statements : [])
}

output "frontend_url" {
  description = "Public HTTPS URL the site is served from, behind the access gate when it is on."
  value       = module.frontend.frontend_url
}

output "api_url" {
  description = "Origin the frontend calls. With the gate on, only signed-cookie or origin-verified requests pass its authorizer."
  value       = module.api.api_url
}

output "deploy_role_arn" {
  description = "Role the staging deploy job assumes; it can read the gate's parameters when the gate is on."
  value       = module.deploy_role.role_arn
}
