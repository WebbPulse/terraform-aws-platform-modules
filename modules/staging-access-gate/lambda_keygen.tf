data "archive_file" "keygen" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/keygen"
  output_path = "${path.module}/.build/keygen.zip"
}

resource "aws_cloudwatch_log_group" "keygen" {
  name              = "/aws/lambda/${var.name}-access-gate-keygen"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role" "keygen" {
  name = "${var.name}-access-gate-keygen"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "keygen" {
  name = "access-gate-keygen"
  role = aws_iam_role.keygen.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.keygen.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:PutParameter"]
        Resource = local.signing_key_parameter_arn
      },
      {
        Effect    = "Allow"
        Action    = ["kms:Encrypt"]
        Resource  = data.aws_kms_alias.ssm.target_key_arn
        Condition = { StringEquals = { "kms:ViaService" = ["ssm.${local.region}.amazonaws.com"] } }
      },
    ]
  })
}

resource "aws_lambda_function" "keygen" {
  function_name = "${var.name}-access-gate-keygen"
  description   = "Generates the ${var.name} access gate cookie signing key, writes the private half to SSM and returns only the public half."
  role          = aws_iam_role.keygen.arn

  filename         = data.archive_file.keygen.output_path
  source_code_hash = data.archive_file.keygen.output_base64sha256
  handler          = "index.handler"
  runtime          = "nodejs26.x"
  architectures    = ["arm64"]
  memory_size      = 256
  timeout          = 30

  depends_on = [aws_cloudwatch_log_group.keygen, aws_iam_role_policy.keygen]
}

resource "aws_lambda_invocation" "keygen" {
  function_name = aws_lambda_function.keygen.function_name

  input = jsonencode({
    parameter_name = local.signing_key_parameter_name
  })

  triggers = {
    signing_key_version = tostring(var.signing_key_version)
    parameter_name      = local.signing_key_parameter_name
  }
}
