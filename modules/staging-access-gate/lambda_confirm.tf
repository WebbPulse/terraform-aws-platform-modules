data "archive_file" "confirm" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/confirm"
  output_path = "${path.module}/.build/confirm.zip"
}

resource "aws_cloudwatch_log_group" "confirm" {
  name              = "/aws/lambda/${var.name}-access-gate-confirm"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role" "confirm" {
  name = "${var.name}-access-gate-confirm"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "confirm" {
  name = "access-gate-confirm"
  role = aws_iam_role.confirm.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.confirm.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["cognito-idp:AdminGetUser", "cognito-idp:AdminSetUserPassword"]
        Resource = aws_cognito_user_pool.this.arn
      },
    ]
  })
}

resource "aws_lambda_function" "confirm" {
  function_name = "${var.name}-access-gate-confirm"
  description   = "Confirms new ${var.name} access gate users with a random password it never returns, so their first sign-in is the forgot-password code."
  role          = aws_iam_role.confirm.arn

  filename         = data.archive_file.confirm.output_path
  source_code_hash = data.archive_file.confirm.output_base64sha256
  handler          = "index.handler"
  runtime          = "nodejs22.x"
  architectures    = ["arm64"]
  memory_size      = 128
  timeout          = 30

  depends_on = [aws_cloudwatch_log_group.confirm, aws_iam_role_policy.confirm]
}

resource "aws_lambda_invocation" "confirm" {
  for_each = local.allowed_usernames

  function_name = aws_lambda_function.confirm.function_name

  input = jsonencode({
    user_pool_id = aws_cognito_user_pool.this.id
    username     = aws_cognito_user.allowed[each.key].username
  })

  triggers = {
    user_sub = aws_cognito_user.allowed[each.key].sub
  }
}
