resource "aws_lambda_function_url" "operator" {
  count = var.operator_endpoint_enabled ? 1 : 0

  function_name      = module.generator.function_name
  authorization_type = "AWS_IAM"
  invoke_mode        = "BUFFERED"
}

data "aws_iam_policy_document" "operator" {
  statement {
    sid       = "PostIncidentNotes"
    actions   = ["lambda:InvokeFunctionUrl"]
    resources = [module.generator.function_arn]

    condition {
      test     = "StringEquals"
      variable = "lambda:FunctionUrlAuthType"
      values   = ["AWS_IAM"]
    }
  }

  statement {
    sid       = "InvokeTheGenerator"
    actions   = ["lambda:InvokeFunction"]
    resources = [module.generator.function_arn]
  }
}
