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

resource "aws_ssm_parameter" "signing_key_pair_id" {
  name        = "${local.ssm_prefix}/signing-key-pair-id"
  description = "CloudFront public key id for the CloudFront-Key-Pair-Id cookie, paired with the private key in ${local.signing_key_parameter_name}. Terraform rewrites it in the same apply that rotates the key, so anything minting session cookies reads a matching pair."
  type        = "String"
  value       = aws_cloudfront_public_key.signing.id
  tier        = "Standard"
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
