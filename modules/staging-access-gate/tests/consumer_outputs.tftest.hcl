mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-west-2:123456789012:function:mock"
      invoke_arn = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:mock/invocations"
    }
  }

  mock_resource "aws_lambda_function_url" {
    defaults = {
      function_url = "https://mocklogin.lambda-url.us-west-2.on.aws/"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/mock"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/mock"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::123456789012:function/mock"
    }
  }

  mock_resource "aws_lambda_invocation" {
    defaults = {
      result = "{\"public_key_pem\":\"-----BEGIN PUBLIC KEY-----\\nMOCK\\n-----END PUBLIC KEY-----\\n\"}"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_kms_alias" {
    defaults = {
      arn            = "arn:aws:kms:us-west-2:123456789012:alias/aws/ssm"
      target_key_arn = "arn:aws:kms:us-west-2:123456789012:key/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
      target_key_id  = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
    }
  }
}

variables {
  name           = "example-staging"
  cookie_domain  = "staging.example.com"
  site_host      = "www.staging.example.com"
  allowed_emails = ["owner@example.com"]
}

run "ci_reader_statements_grant_only_the_two_gate_parameters_the_ssm_key_and_the_authorizer" {
  command = apply

  override_resource {
    target = aws_ssm_parameter.signing_key_pair_id
    values = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-key-pair-id"
    }
  }

  override_resource {
    target = aws_lambda_function.authorizer
    values = {
      arn = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-access-gate-authorizer"
    }
  }

  assert {
    condition     = length(output.ci_reader_policy_statements) == 3
    error_message = "The CI reader grant is exactly three statements, for SSM, KMS and the authorizer package, so a consumer concatenating it into a deploy policy gets nothing it did not ask for."
  }

  assert {
    condition     = output.ci_reader_policy_statements[0].sid == "ReadGateParameters" && output.ci_reader_policy_statements[0].actions == ["ssm:GetParameter"]
    error_message = "The first statement must be ReadGateParameters granting ssm:GetParameter only; the e2e suite reads each parameter by name and needs no list or path access."
  }

  assert {
    condition     = toset(output.ci_reader_policy_statements[0].resources) == toset([aws_ssm_parameter.origin_verify.arn, "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-private-key", "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-key-pair-id"]) && length(output.ci_reader_policy_statements[0].resources) == 3
    error_message = "ssm:GetParameter must name the origin verification, signing key and signing key pair id parameters and nothing else."
  }

  assert {
    condition     = output.ci_reader_policy_statements[1].sid == "DecryptGateParameters" && output.ci_reader_policy_statements[1].actions == ["kms:Decrypt"]
    error_message = "The second statement must be DecryptGateParameters granting kms:Decrypt only, which is all SSM needs to return a SecureString with decryption."
  }

  assert {
    condition     = output.ci_reader_policy_statements[1].resources == [data.aws_kms_alias.ssm.target_key_arn]
    error_message = "kms:Decrypt must be granted on the key alias/aws/ssm resolves to, which is the key the gate's SecureString parameters are encrypted with because they name no key_id."
  }

  assert {
    condition     = alltrue([for s in output.ci_reader_policy_statements : alltrue([for r in s.resources : r != "*" && !endswith(r, ":key/*")])])
    error_message = "No gate reader statement may grant on * or on every key in the account. That wildcard is the least-privilege gap this output exists to close in the products that hand-wrote it."
  }

  assert {
    condition     = output.ci_reader_policy_statements[1].condition == { StringEquals = { "kms:ViaService" = ["ssm.us-west-2.amazonaws.com"] } }
    error_message = "kms:Decrypt must carry kms:ViaService naming SSM in the gate's own region, so the deploy role can only decrypt through SSM and not call KMS directly with the key."
  }

  assert {
    condition     = output.ci_reader_policy_statements[0].condition == null
    error_message = "The SSM statement carries no condition; github-actions-role treats a null condition as none, while an empty map would be rejected by its validation."
  }

  assert {
    condition     = output.ci_reader_policy_statements[2].sid == "ReadGateAuthorizerPackage" && output.ci_reader_policy_statements[2].actions == ["lambda:GetFunction"] && output.ci_reader_policy_statements[2].condition == null
    error_message = "The third statement must be ReadGateAuthorizerPackage granting lambda:GetFunction only, which returns the presigned package URL the e2e suite reads identity_jwt_config.json from."
  }

  assert {
    condition     = output.ci_reader_policy_statements[2].resources == ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-access-gate-authorizer"] && output.ci_reader_policy_statements[2].resources == [output.authorizer_function_arn]
    error_message = "lambda:GetFunction must name exactly the gate's own unqualified authorizer function, not the login function, a :* qualifier or a wildcard."
  }
}

run "ci_reader_statements_for_origin_verify_only_leave_out_the_signing_key_and_key_pair_id" {
  command = apply

  variables {
    ci_reader_parameters = ["origin_verify"]
  }

  override_resource {
    target = aws_ssm_parameter.signing_key_pair_id
    values = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-key-pair-id"
    }
  }

  assert {
    condition     = output.ci_reader_policy_statements[0].sid == "ReadGateParameters" && length(output.ci_reader_policy_statements[0].resources) == 1 && output.ci_reader_policy_statements[0].resources[0] == aws_ssm_parameter.origin_verify.arn && !contains(output.ci_reader_policy_statements[0].resources, "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-private-key") && !contains(output.ci_reader_policy_statements[0].resources, aws_ssm_parameter.signing_key_pair_id.arn)
    error_message = "With ci_reader_parameters = [\"origin_verify\"], ssm:GetParameter must name the origin verification parameter alone: a suite that never signs gate cookies has no use for the signing key or its key pair id."
  }

  assert {
    condition     = length(output.ci_reader_policy_statements) == 3 && output.ci_reader_policy_statements[1].sid == "DecryptGateParameters" && output.ci_reader_policy_statements[2].sid == "ReadGateAuthorizerPackage"
    error_message = "Narrowing the parameters must keep the kms:Decrypt and authorizer package statements, which the origin verification read still needs."
  }
}

run "ci_reader_statements_for_signing_key_only_leave_out_origin_verify" {
  command = apply

  variables {
    ci_reader_parameters = ["signing_key"]
  }

  override_resource {
    target = aws_ssm_parameter.signing_key_pair_id
    values = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-key-pair-id"
    }
  }

  assert {
    condition     = length(output.ci_reader_policy_statements[0].resources) == 2 && toset(output.ci_reader_policy_statements[0].resources) == toset(["arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-private-key", "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-key-pair-id"])
    error_message = "With ci_reader_parameters = [\"signing_key\"], ssm:GetParameter must name the signing key and signing key pair id parameters and not the origin verification value."
  }

  assert {
    condition     = length(output.ci_reader_policy_statements) == 3
    error_message = "Narrowing the parameters must not add or drop a statement."
  }
}

run "ci_reader_parameters_rejects_an_empty_set" {
  command = plan

  variables {
    ci_reader_parameters = []
  }

  expect_failures = [var.ci_reader_parameters]
}

run "ci_reader_parameters_rejects_an_unknown_parameter" {
  command = plan

  variables {
    ci_reader_parameters = ["origin_verify", "signing_key_pair_id"]
  }

  expect_failures = [var.ci_reader_parameters]
}

run "spa_frontend_access_gate_carries_every_gate_field_spa_frontend_reads" {
  command = apply

  assert {
    condition     = output.spa_frontend_access_gate.key_group_id == output.key_group_id
    error_message = "key_group_id must be the gate's signing key group, the one spa-frontend sets as trusted_key_groups."
  }

  assert {
    condition     = output.spa_frontend_access_gate.viewer_request_function_arn == output.viewer_request_function_arn
    error_message = "viewer_request_function_arn must be the gate's CloudFront Function."
  }

  assert {
    condition     = output.spa_frontend_access_gate.login_origin_domain_name == output.login_origin_domain_name && output.spa_frontend_access_gate.login_origin_access_control_id == output.login_origin_access_control_id
    error_message = "The login origin's domain and origin access control must match the gate's own outputs, or CloudFront cannot reach the login function URL."
  }

  assert {
    condition     = output.spa_frontend_access_gate.auth_path_pattern == "/_auth/*" && output.spa_frontend_access_gate.session_required_path == "/_auth/session-required"
    error_message = "The auth path pattern and the session-required path must be the gate's, which with the default prefix are /_auth/* and /_auth/session-required, the same value spa-frontend derives itself, so adopting the output plans no distribution change."
  }

  assert {
    condition     = output.spa_frontend_access_gate.cache_policy_id_caching_disabled == output.cache_policy_id_caching_disabled && output.spa_frontend_access_gate.origin_request_policy_id_all_viewer_except_host_header == output.origin_request_policy_id_all_viewer_except_host_header
    error_message = "The managed cache and origin request policy ids must be passed through unchanged for the login behavior."
  }

  assert {
    condition     = length(setsubtract(keys(output.spa_frontend_access_gate), ["key_group_id", "viewer_request_function_arn", "login_origin_domain_name", "login_origin_access_control_id", "auth_path_pattern", "cache_policy_id_caching_disabled", "origin_request_policy_id_all_viewer_except_host_header", "session_required_path", "unsigned_document_routes"])) == 0
    error_message = "The object must hold only gate-derived fields. login_origin_id, sign_spa_shell and the API proxy members are distribution choices left to spa-frontend's defaults, and the origin verification secret stays out so the object is not sensitive."
  }

  assert {
    condition     = !issensitive(output.spa_frontend_access_gate)
    error_message = "The object must not be sensitive: spa-frontend documents that a sensitive access_gate redacts every member and plans a spurious distribution update."
  }
}

run "the_key_pair_id_is_published_beside_the_signing_key_and_follows_the_public_key" {
  command = apply

  assert {
    condition     = aws_ssm_parameter.signing_key_pair_id.name == "/example-staging/access-gate/signing-key-pair-id" && output.signing_key_pair_id_ssm_parameter_name == aws_ssm_parameter.signing_key_pair_id.name
    error_message = "The key pair id parameter must sit beside signing-private-key under the gate's SSM prefix, named signing-key-pair-id, where the shared e2e workflow reads it."
  }

  assert {
    condition     = nonsensitive(aws_ssm_parameter.signing_key_pair_id.value) == aws_cloudfront_public_key.signing.id && output.signing_key_pair_id == aws_cloudfront_public_key.signing.id
    error_message = "The parameter must hold the CloudFront public key id, so a key rotation rewrites it in the same apply and e2e never pairs a new key with an old id."
  }

  assert {
    condition     = aws_ssm_parameter.signing_key_pair_id.type == "String"
    error_message = "The key pair id is public, so it is a plain String parameter that needs no KMS grant to read."
  }
}

run "unsigned_document_routes_is_off_by_default_and_leaves_the_function_unchanged" {
  command = apply

  assert {
    condition     = output.spa_frontend_access_gate.unsigned_document_routes == false && !strcontains(aws_cloudfront_function.gate.code, "SIGNING_KEY_PAIR_ID") && !strcontains(aws_cloudfront_function.gate.code, "%%{")
    error_message = "Without unsigned_document_routes the gate function must render as before, with no key pair id check and no leftover template directive."
  }
}

run "unsigned_document_routes_checks_this_applys_key_pair_id" {
  command = apply

  variables {
    unsigned_document_routes = true
  }

  assert {
    condition     = output.spa_frontend_access_gate.unsigned_document_routes == true
    error_message = "spa_frontend_access_gate must carry unsigned_document_routes, which spa-frontend requires alongside api_origin."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.gate.code, "var SIGNING_KEY_PAIR_ID = '${aws_cloudfront_public_key.signing.id}';") && strcontains(aws_cloudfront_function.gate.code, "function isDocument(") && strcontains(aws_cloudfront_function.gate.code, "next = safeNext(next);")
    error_message = "The function must compare the session's key pair id with the public key from the same apply, refuse non-document paths and sanitize the login return path."
  }
}
