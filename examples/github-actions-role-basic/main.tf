terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

module "github_actions_role" {
  source = "../../modules/github-actions-role"

  role_name = "example-production-github-actions-deploy"
  subjects  = ["repo:WebbPulse/example:environment:production"]

  codeartifact_read      = {}
  lambda_artifact_upload = {}

  lambda_image_deploy = {
    function_arns = [aws_lambda_function.api.arn]
  }

  spa_deploy = {
    bucket_arns       = [aws_s3_bucket.frontend.arn]
    distribution_arns = [aws_cloudfront_distribution.frontend.arn]
  }
}

output "github_actions_role_arn" {
  description = "IAM role ARN for GitHub Actions OIDC deployments"
  value       = module.github_actions_role.role_arn
}

resource "aws_s3_bucket" "frontend" {
  bucket = "example-production-frontend"
}

resource "aws_lambda_function" "api" {
  function_name = "example-production-api"
  role          = aws_iam_role.lambda.arn
  handler       = "index.handler"
  runtime       = "nodejs22.x"
  s3_bucket     = module.github_actions_role.lambda_artifact_bucket_name
  s3_key        = "api.zip"
}

resource "aws_iam_role" "lambda" {
  name = "example-production-api"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_cloudfront_distribution" "frontend" {
  enabled             = true
  default_root_object = "index.html"

  origin {
    domain_name = aws_s3_bucket.frontend.bucket_regional_domain_name
    origin_id   = "s3-frontend"
  }

  default_cache_behavior {
    target_origin_id       = "s3-frontend"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
