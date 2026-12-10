module "frontend" {
  source = "../spa-frontend"

  name = var.name

  aliases             = local.aliases
  acm_certificate_arn = var.domain == null ? null : var.acm_certificate_arn
  price_class         = var.price_class
  comment             = "${var.name} status page"

  create_dns_records = var.create_dns_record
  zone_id            = var.zone_id
  dns_records        = var.domain == null ? {} : { status = var.domain }

  security_headers = {
    content_security_policy = {
      mode = var.content_security_policy_mode
    }
  }

  tags = var.tags
}

module "incidents" {
  source = "../dynamodb-tables"

  name_prefix = var.name

  tables = {
    (local.table_key) = local.incidents_table
  }

  point_in_time_recovery = var.incidents_point_in_time_recovery
  deletion_protection    = var.incidents_deletion_protection

  tags = var.tags
}

module "generator" {
  source = "../lambda-function"

  function_name = local.function_name
  description   = "Renders the ${var.name} status page from CloudWatch alarm state and incident notes."

  package_type  = var.generator.package_type
  runtime       = local.is_image ? null : var.generator.runtime
  handler       = local.is_image ? null : var.generator.handler
  image_config  = local.is_image ? var.generator.image_config : null
  architectures = var.generator.architectures
  memory_size   = var.generator.memory_size
  timeout       = var.generator.timeout
  tracing_mode  = var.generator.tracing_mode

  reserved_concurrent_executions = var.generator.reserved_concurrency

  attach_xray_write_policy = var.generator.tracing_mode == "Active"

  code = var.generator.code

  environment_variables = merge(var.generator.environment_variables, local.handler_environment)

  log_retention_days = var.generator.log_retention_days
  enable_log_write   = true

  dynamodb_access = {
    read_write = [module.incidents.table_arns[local.table_key]]
  }

  tags = var.tags
}

data "aws_iam_policy_document" "generator" {
  statement {
    sid       = "ReadAlarmState"
    actions   = ["cloudwatch:DescribeAlarms"]
    resources = ["*"]
  }

  statement {
    sid       = "PublishThePage"
    actions   = ["s3:PutObject"]
    resources = ["${module.frontend.bucket_arn}/*"]
  }

  dynamic "statement" {
    for_each = var.invalidate_on_change ? [1] : []

    content {
      sid       = "InvalidateThePage"
      actions   = ["cloudfront:CreateInvalidation"]
      resources = [module.frontend.distribution_arn]
    }
  }
}

resource "aws_iam_role_policy" "generator" {
  name   = "status-page"
  role   = module.generator.role_id
  policy = data.aws_iam_policy_document.generator.json
}
