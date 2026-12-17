ephemeral "random_password" "origin_verify" {
  length  = 48
  special = false
}

resource "aws_ssm_parameter" "origin_verify" {
  name             = "${local.ssm_prefix}/origin-verify"
  description      = "Value of the ${var.origin_verify_header_name} header a direct caller sends to the HTTP API. The authorizer admits a request carrying it or a valid session cookie. Written once per origin_verify_version and never stored in Terraform state."
  type             = "SecureString"
  value_wo         = ephemeral.random_password.origin_verify.result
  value_wo_version = var.origin_verify_version
  tier             = "Standard"
}

removed {
  from = aws_ssm_parameter.signing_key

  lifecycle {
    destroy = false
  }
}

data "aws_kms_alias" "ssm" {
  name = "alias/aws/ssm"

  depends_on = [aws_ssm_parameter.origin_verify]
}
