terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

variable "status_certificate_arn" {
  description = "ACM certificate in us-east-1 covering *.status.staging.example.com, for the status page distribution."
  type        = string
  default     = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
}

locals {
  distributions = {
    dashboard = {
      aliases         = ["www.staging.example.com"]
      certificate_arn = null
    }
    status = {
      aliases         = ["*.status.staging.example.com"]
      certificate_arn = var.status_certificate_arn
    }
  }
}

resource "aws_cloudfront_key_value_store" "status_hosts" {
  name    = "example-staging-status-hosts"
  comment = "Maps each status page host to the folder its pages live in."
}

module "gate" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/staging-access-gate"
  version = "2.88.0"

  name           = "example-staging"
  cookie_domain  = "staging.example.com"
  site_host      = "www.staging.example.com"
  allowed_emails = ["someone@example.com"]

  viewer_request_handlers = {
    dashboard = {
      handler_js = file("${path.module}/dashboard_handler.js")
    }
    status = {
      handler_js           = file("${path.module}/status_handler.js")
      key_value_store_arns = [aws_cloudfront_key_value_store.status_hosts.arn]
    }
  }
}

resource "aws_cloudfront_distribution" "site" {
  for_each = local.distributions

  enabled = true
  aliases = each.value.aliases

  origin {
    domain_name              = aws_s3_bucket.site[each.key].bucket_regional_domain_name
    origin_id                = "s3"
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  origin {
    domain_name              = module.gate.login_origin_domain_name
    origin_id                = "access-gate-login"
    origin_access_control_id = module.gate.login_origin_access_control_id

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id       = "s3"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6"
    trusted_key_groups     = [module.gate.key_group_id]

    function_association {
      event_type   = "viewer-request"
      function_arn = module.gate.viewer_request_function_arns[each.key]
    }
  }

  ordered_cache_behavior {
    path_pattern             = module.gate.auth_path_pattern
    target_origin_id         = "access-gate-login"
    viewer_protocol_policy   = "https-only"
    allowed_methods          = ["GET", "HEAD", "OPTIONS"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = module.gate.cache_policy_id_caching_disabled
    origin_request_policy_id = module.gate.origin_request_policy_id_all_viewer_except_host_header

    function_association {
      event_type   = "viewer-request"
      function_arn = module.gate.viewer_request_function_arns[each.key]
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = each.value.certificate_arn == null
    acm_certificate_arn            = each.value.certificate_arn
    ssl_support_method             = each.value.certificate_arn == null ? null : "sni-only"
    minimum_protocol_version       = each.value.certificate_arn == null ? null : "TLSv1.2_2021"
  }
}

resource "aws_s3_bucket" "site" {
  for_each = local.distributions

  bucket = "example-staging-${each.key}"
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "example-staging-site"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

output "viewer_request_function_arns" {
  description = "The viewer-request function each distribution runs, keyed like local.distributions."
  value       = module.gate.viewer_request_function_arns
}

output "distribution_domain_names" {
  description = "CloudFront domain name of each gated distribution, for the DNS records that point the aliases at it."
  value       = { for k, d in aws_cloudfront_distribution.site : k => d.domain_name }
}
