data "archive_file" "settings_publisher" {
  count = var.publish_settings_changes ? 1 : 0

  type             = "zip"
  output_path      = "${path.module}/.build/lambda-api-settings-publisher.zip"
  output_file_mode = "0644"

  source {
    filename = "index.py"
    content  = file("${path.module}/lambda/settings_publisher/index.py")
  }
}

resource "aws_cloudwatch_log_group" "settings_publisher" {
  count = var.publish_settings_changes ? 1 : 0

  name              = local.settings_publisher_log_group_name
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_iam_role" "settings_publisher" {
  count = var.publish_settings_changes ? 1 : 0

  name = local.settings_publisher_function_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "settings_publisher" {
  count = var.publish_settings_changes ? 1 : 0

  name = "publish-lambda-settings"
  role = aws_iam_role.settings_publisher[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(local.settings_publisher_grants, [{
      Sid      = "WriteOwnLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["${aws_cloudwatch_log_group.settings_publisher[0].arn}:*"]
    }])
  })
}

resource "aws_lambda_function" "settings_publisher" {
  count = var.publish_settings_changes ? 1 : 0

  function_name = local.settings_publisher_function_name
  description   = "Publishes ${var.name} functions and moves their aliases when Terraform changes only their settings."
  role          = aws_iam_role.settings_publisher[0].arn

  filename         = data.archive_file.settings_publisher[0].output_path
  source_code_hash = data.archive_file.settings_publisher[0].output_base64sha256
  handler          = "index.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  memory_size      = 128
  timeout          = 900

  logging_config {
    log_format = "JSON"
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.settings_publisher, aws_iam_role_policy.settings_publisher]
}

resource "aws_lambda_invocation" "publish_settings" {
  for_each = var.publish_settings_changes ? local.functions : {}

  function_name = aws_lambda_function.settings_publisher[0].function_name

  input = jsonencode({
    function_name = each.value.function_name
    aliases       = local.deploy_targets[each.value.function_name]
    health_event  = each.key == "api" ? local.warm_ping_input : null
  })

  triggers = {
    settings = sha256(jsonencode(local.versioned_settings[each.key]))
  }

  depends_on = [aws_lambda_function.ci_managed, aws_lambda_alias.ci_managed]
}
