data "archive_file" "pruner" {
  count = var.prune_versions ? 1 : 0

  type             = "zip"
  output_path      = "${path.module}/.build/lambda-api-pruner.zip"
  output_file_mode = "0644"

  source {
    filename = "index.py"
    content  = file("${path.module}/lambda/pruner/index.py")
  }
}

resource "aws_cloudwatch_log_group" "pruner" {
  count = var.prune_versions ? 1 : 0

  name              = local.pruner_log_group_name
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_iam_role" "pruner" {
  count = var.prune_versions ? 1 : 0

  name = local.pruner_function_name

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

resource "aws_iam_role_policy" "pruner" {
  count = var.prune_versions ? 1 : 0

  name   = "prune-lambda-versions"
  role   = aws_iam_role.pruner[0].id
  policy = local.pruner_policy_json
}

resource "aws_lambda_function" "pruner" {
  count = var.prune_versions ? 1 : 0

  function_name = local.pruner_function_name
  description   = "Deletes published versions of ${var.name} functions that no alias points at, keeping the newest ${var.prune_keep_versions}."
  role          = aws_iam_role.pruner[0].arn

  filename         = data.archive_file.pruner[0].output_path
  source_code_hash = data.archive_file.pruner[0].output_base64sha256
  handler          = "index.handler"
  runtime          = "python3.13"
  architectures    = ["arm64"]
  memory_size      = 128
  timeout          = 120

  environment {
    variables = {
      PRUNE_FUNCTION_NAMES = join(",", local.prune_function_names)
      PRUNE_KEEP_VERSIONS  = tostring(var.prune_keep_versions)
    }
  }

  logging_config {
    log_format = "JSON"
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.pruner, aws_iam_role_policy.pruner]
}

resource "aws_lambda_invocation" "prune" {
  count = var.prune_versions && !local.ci_managed ? 1 : 0

  function_name = aws_lambda_function.pruner[0].function_name
  input         = local.prune_input

  triggers = {
    for k, a in aws_lambda_alias.terraform_managed : k => a.function_version
  }
}

resource "aws_cloudwatch_event_rule" "prune" {
  count = var.prune_versions ? 1 : 0

  name                = local.pruner_function_name
  description         = "Runs ${local.pruner_function_name} to delete versions no alias points at."
  schedule_expression = var.prune_schedule_expression

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "prune" {
  count = var.prune_versions ? 1 : 0

  rule      = aws_cloudwatch_event_rule.prune[0].name
  target_id = "prune"
  arn       = aws_lambda_function.pruner[0].arn
  input     = local.prune_input

  depends_on = [aws_lambda_permission.prune]
}

resource "aws_lambda_permission" "prune" {
  count = var.prune_versions ? 1 : 0

  statement_id  = "AllowScheduledPrune"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.pruner[0].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.prune[0].arn
}
