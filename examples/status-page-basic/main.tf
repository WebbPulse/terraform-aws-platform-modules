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

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

locals {
  name   = "example-production-status"
  domain = "example.com"
  host   = "status.${local.domain}"
}

data "aws_route53_zone" "this" {
  name = local.domain
}

resource "aws_acm_certificate" "status" {
  provider = aws.us_east_1

  domain_name       = local.host
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.status.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }

  zone_id         = data.aws_route53_zone.this.zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "status" {
  provider = aws.us_east_1

  certificate_arn         = aws_acm_certificate.status.arn
  validation_record_fqdns = [for record in aws_route53_record.cert_validation : record.fqdn]
}

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  alarm_name          = "example-production-api-5xx"
  namespace           = "AWS/ApiGateway"
  metric_name         = "5xx"
  dimensions          = { ApiId = "abc123defg" }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "runs_start_latency" {
  alarm_name          = "example-production-runs-start-latency"
  namespace           = "WebbPulse/Application"
  metric_name         = "run_start_latency_ms"
  extended_statistic  = "p95"
  period              = 300
  evaluation_periods  = 1
  threshold           = 60000
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}

module "status" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/status-page"
  version = "2.58.0"

  name  = local.name
  title = "Example status"

  components = {
    api = {
      name        = "Control API"
      description = "The public REST API"
      position    = 1
      alarm_arns  = [aws_cloudwatch_metric_alarm.api_5xx.arn]
    }
    runs = {
      name       = "Runs"
      position   = 2
      alarm_arns = [aws_cloudwatch_metric_alarm.runs_start_latency.arn]
    }
  }

  domain              = local.host
  acm_certificate_arn = aws_acm_certificate_validation.status.certificate_arn
  create_dns_record   = true
  zone_id             = data.aws_route53_zone.this.zone_id

  generator = {
    code = {
      s3_bucket = "example-production-lambda-artifacts"
      s3_key    = "status-page/webbpulse-status-page.zip"
    }
  }
}

data "aws_iam_policy_document" "operator_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::123456789012:root"]
    }
  }
}

resource "aws_iam_role" "operator" {
  name               = "example-production-status-operator"
  assume_role_policy = data.aws_iam_policy_document.operator_assume.json
}

resource "aws_iam_role_policy" "operator" {
  name   = "status-page-operator"
  role   = aws_iam_role.operator.id
  policy = module.status.operator_policy_json
}

output "status_page_url" {
  description = "Public URL of the status page."
  value       = module.status.page_url
}

output "operator_endpoint_url" {
  description = "Function URL operators post incident notes to with SigV4."
  value       = module.status.operator_endpoint_url
}
