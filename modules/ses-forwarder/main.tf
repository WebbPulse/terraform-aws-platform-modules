data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  partition  = data.aws_partition.current.partition
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  function_name         = "${var.name}-ses-forwarder"
  routes_parameter_name = coalesce(var.routes_parameter_name, "/${var.name}/forwarder/routes")
  sending_identity      = coalesce(var.sending_identity, split("@", var.from_address)[1])

  ses_arn_prefix        = "arn:${local.partition}:ses:${local.region}:${local.account_id}"
  sending_identity_arn  = "${local.ses_arn_prefix}:identity/${local.sending_identity}"
  configuration_set_arn = var.configuration_set_name == null ? null : "${local.ses_arn_prefix}:configuration-set/${var.configuration_set_name}"

  send_resources = compact(concat(
    [local.sending_identity_arn, local.configuration_set_arn],
    var.additional_send_resource_arns,
  ))

  routes_seed = jsonencode({
    routes  = var.routes
    default = var.default_destinations
  })

  base_statements = [
    {
      Sid      = "WriteOwnLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.this.arn}:*"
    },
    {
      Sid      = "ReadInboundMessages"
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = "arn:${local.partition}:s3:::${var.mail_bucket_name}/${var.mail_object_prefix}*"
    },
    {
      Sid      = "ReadRoutes"
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = aws_ssm_parameter.routes.arn
    },
    {
      Sid      = "SendAsTheForwardingIdentity"
      Effect   = "Allow"
      Action   = ["ses:SendRawEmail"]
      Resource = local.send_resources
    },
  ]

  kms_statements = var.mail_bucket_kms_key_arn == null ? [] : [{
    Sid      = "DecryptInboundMessages"
    Effect   = "Allow"
    Action   = ["kms:Decrypt"]
    Resource = var.mail_bucket_kms_key_arn
  }]
}

data "archive_file" "forwarder" {
  type        = "zip"
  source_file = "${path.module}/lambda/forwarder/forwarder.py"
  output_path = "${path.module}/.build/forwarder.zip"
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_ssm_parameter" "routes" {
  name           = local.routes_parameter_name
  description    = "Routing document for ${local.function_name}: address or @domain to destinations, plus a default. Edited in place; Terraform only seeds it."
  type           = "String"
  tier           = "Standard"
  insecure_value = local.routes_seed
  tags           = var.tags

  lifecycle {
    ignore_changes = [insecure_value]
  }
}

resource "aws_iam_role" "this" {
  name = local.function_name
  tags = var.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "this" {
  name = "ses-forwarder"
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = concat(local.base_statements, local.kms_statements)
  })
}

resource "aws_lambda_function" "this" {
  function_name = local.function_name
  description   = "Forwards mail SES receives to external mailboxes, as ${var.from_address}."
  role          = aws_iam_role.this.arn

  filename         = data.archive_file.forwarder.output_path
  source_code_hash = data.archive_file.forwarder.output_base64sha256
  handler          = "forwarder.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  memory_size      = var.memory_size
  timeout          = var.timeout
  tags             = var.tags

  environment {
    variables = {
      MAIL_BUCKET            = var.mail_bucket_name
      MAIL_PREFIX            = var.mail_object_prefix
      ROUTES_PARAMETER       = aws_ssm_parameter.routes.name
      ROUTES_TTL_SECONDS     = tostring(var.routes_cache_seconds)
      FROM_ADDRESS           = var.from_address
      FROM_LABEL             = var.from_label
      CONFIGURATION_SET_NAME = var.configuration_set_name == null ? "" : var.configuration_set_name
      MAX_MESSAGE_BYTES      = tostring(var.max_message_bytes)
      TRUSTED_SENDER_DOMAINS = join(",", var.trusted_sender_domains)
      STORE_ONLY_ADDRESSES   = join(",", var.store_only_addresses)
    }
  }

  depends_on = [aws_cloudwatch_log_group.this, aws_iam_role_policy.this]
}

resource "aws_lambda_permission" "ses" {
  statement_id   = "AllowSesReceiptRuleInvoke"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.this.function_name
  principal      = "ses.amazonaws.com"
  source_account = local.account_id
  source_arn     = var.receipt_rule_arn
}
