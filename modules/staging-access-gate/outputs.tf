output "key_group_id" {
  description = "CloudFront key group to set as trusted_key_groups on every behavior that must require a session."
  value       = aws_cloudfront_key_group.signing.id
}

output "viewer_request_function_arns" {
  description = "ARN of the viewer-request function for each viewer_request_handlers key, keyed the same way. Associate each with the default behavior, the login behavior and any unsigned fallback behavior of the distribution that key gates. Empty when viewer_request_handlers is."
  value       = { for k, f in aws_cloudfront_function.handler : k => f.arn }
}

output "spa_frontend_access_gates" {
  description = "spa_frontend_access_gate for each viewer_request_handlers key, with viewer_request_function_arn set to that key's function, so each gated distribution takes its own object. Empty when viewer_request_handlers is."
  value       = { for k, f in aws_cloudfront_function.handler : k => merge(local.spa_frontend_access_gate, { viewer_request_function_arn = f.arn }) }
}

output "viewer_request_function_arn" {
  description = "CloudFront Function to associate as viewer-request on the default behavior, on the login behavior, and on any unsigned fallback behavior such as /index.html."
  value       = aws_cloudfront_function.gate.arn
}

output "login_origin_domain_name" {
  description = "Origin domain name for the login Lambda function URL."
  value       = local.login_origin_domain_name
}

output "login_origin_access_control_id" {
  description = "Origin access control id to set on the login origin."
  value       = aws_cloudfront_origin_access_control.login.id
}

output "auth_path_pattern" {
  description = "Path pattern for the ordered cache behavior that routes to the login origin."
  value       = local.auth_path_pattern
}

output "session_required_path" {
  description = "Login origin path serving the sign-in-required page; the consuming distribution maps its 403 custom error response here so a refused deep link or asset reaches login instead of the SPA shell."
  value       = local.session_required_path
}

output "api_path_pattern" {
  description = "Path pattern for the ordered cache behavior that routes to the API origin."
  value       = local.api_path_pattern
}

output "origin_verify_header_name" {
  description = "Name of the header a direct caller sends with the value it reads from origin_verify_ssm_parameter_name."
  value       = var.origin_verify_header_name
}

output "origin_verify_header_value" {
  description = "Deprecated since 2.83.0 and always null; removed in a later release. The value is now generated ephemerally and written write-only, so Terraform never holds it to output. Read it at runtime from origin_verify_ssm_parameter_name instead."
  value       = null
  sensitive   = true
}

output "origin_verify_ssm_parameter_name" {
  description = "SSM parameter holding the origin verification header value, for pipelines and backends that need it at runtime. This is the only place the value lives; Terraform state never holds it."
  value       = aws_ssm_parameter.origin_verify.name
}

output "origin_verify_ssm_parameter_arn" {
  description = "ARN of the SSM parameter holding the origin verification header value."
  value       = aws_ssm_parameter.origin_verify.arn
}

output "http_api_authorizer_id" {
  description = "Id of the HTTP API REQUEST authorizer, null when http_api_id was not given."
  value       = one(aws_apigatewayv2_authorizer.origin_verify[*].id)
}

output "user_pool_id" {
  description = "Cognito user pool id."
  value       = aws_cognito_user_pool.this.id
}

output "user_pool_client_id" {
  description = "Cognito app client id used by the login Lambda."
  value       = aws_cognito_user_pool_client.login.id
}

output "hosted_ui_domain" {
  description = "Base URL of the Cognito hosted UI."
  value       = local.hosted_ui_domain
}

output "authorizer_function_arn" {
  description = "Unqualified ARN of the authorizer Lambda function, <name>-access-gate-authorizer. Its deployment package carries identity_jwt_config.json, which the staging e2e suite reads through lambda:GetFunction when E2E_IDENTITY_ROUTE_KEYS is unset."
  value       = aws_lambda_function.authorizer.arn
}

output "login_function_name" {
  description = "Name of the login Lambda function."
  value       = aws_lambda_function.login.function_name
}

output "login_log_group_name" {
  description = "The login Lambda's log group. Each sign-in writes one JSON line with event gate_sign_in, the email, host, viewer ip and user agent, for a subscription filter to alert on."
  value       = aws_cloudwatch_log_group.login.name
}

output "login_log_group_arn" {
  description = "ARN of the login Lambda's log group."
  value       = aws_cloudwatch_log_group.login.arn
}

output "cache_policy_id_caching_disabled" {
  description = "AWS managed CachingDisabled cache policy id, for the login and API behaviors."
  value       = local.cache_policy_caching_disabled
}

output "origin_request_policy_id_all_viewer_except_host_header" {
  description = "AWS managed AllViewerExceptHostHeader origin request policy id, for the login and API behaviors."
  value       = local.origin_request_policy_all_viewer_except_host
}

output "identity_jwt_enforced" {
  description = "Whether the authorizer additionally requires an identity access token. True only when identity_jwt is set and identity_jwt_route_keys names at least one route; either half alone enforces nothing."
  value       = local.identity_jwt_enabled
}

output "identity_jwt_route_keys" {
  description = "The route keys the authorizer requires an identity access token on, sorted, echoed back so a consumer can assert the set in a plan. Empty when nothing is enforced."
  value       = local.identity_jwt_enabled ? local.identity_jwt_route_keys : []
}

output "signing_key_ssm_parameter_name" {
  description = "SSM parameter holding the RSA private key the gate signs CloudFront cookies with. The keygen Lambda writes it and owns it, so Terraform neither manages the parameter nor holds the key. The e2e suite reads it in staging to mint its own session cookies. The parameter is a SecureString; this output is the name only, never the key."
  value       = local.signing_key_parameter_name
}

output "signing_key_ssm_parameter_arn" {
  description = "ARN of the SSM parameter holding the signing private key, for the ssm:GetParameter grant the e2e role needs in staging. The ARN is not secret; the key it names is and stays in the parameter."
  value       = local.signing_key_parameter_arn
}

output "signing_key_pair_id" {
  description = "CloudFront public key id that goes in the CloudFront-Key-Pair-Id cookie. Anything minting a session cookie with the signing key must send this alongside the policy and signature."
  value       = aws_cloudfront_public_key.signing.id
}

output "cookie_domain" {
  description = "Domain the signed session cookies are scoped to when cookie_scope is domain, echoed back so a consumer passes the same value to anything minting cookies rather than restating the staging apex. With cookie_scope host the cookies carry no Domain attribute; see signed_policy_resources."
  value       = var.cookie_domain
}

output "signing_key_pair_id_ssm_parameter_name" {
  description = "SSM String parameter holding signing_key_pair_id, beside the signing key parameter. It changes in the same apply as the key, so e2e can read the id and the key from SSM together instead of from a hand-set variable that lags a rotation."
  value       = aws_ssm_parameter.signing_key_pair_id.name
}

output "signing_key_pair_id_ssm_parameter_arn" {
  description = "ARN of the signing key pair id parameter. ci_reader_policy_statements already grants ssm:GetParameter on it."
  value       = aws_ssm_parameter.signing_key_pair_id.arn
}

output "cookie_scope" {
  description = "The cookie_scope the gate runs with, domain or host, echoed back so anything minting session cookies with the signing key sets the Domain attribute the same way the login Lambda does."
  value       = var.cookie_scope
}

output "signed_policy_resources" {
  description = "Every Resource the login Lambda signs a session policy for, and the only ones the HTTP API authorizer accepts: [\"https://*<cookie_domain>/*\"] with cookie_scope domain, or one https://<host>/* per site_host and additional_hosts entry with cookie_scope host. Anything minting session cookies signs one of these."
  value       = local.signed_policy_resources
}

output "ci_reader_policy_statements" {
  description = "IAM statements, in the github-actions-role policy_statements shape, that let a deploy or e2e role read the gate parameters named in ci_reader_parameters and the authorizer's identity route config: ssm:GetParameter on the origin verification parameter, the signing key and signing key pair id parameters, or both, as ci_reader_parameters selects (both by default), kms:Decrypt on the account's aws/ssm key only through SSM in this region, and lambda:GetFunction on the unqualified authorizer function ARN. No resource is a wildcard. Sids are ReadGateParameters, DecryptGateParameters and ReadGateAuthorizerPackage, so concat them into a policy that has no statements of those names."
  value       = local.ci_reader_policy_statements
}

output "spa_frontend_access_gate" {
  description = "The object spa-frontend's access_gate input takes, built from this gate. CloudFront sends no origin verification header since 2.83.0, so nothing secret goes to spa-frontend. login_origin_id, sign_spa_shell and the API proxy members are left to spa-frontend's defaults; merge() them in to override."
  value       = local.spa_frontend_access_gate
}
