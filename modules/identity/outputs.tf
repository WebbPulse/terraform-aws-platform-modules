output "signing_key_arns" {
  description = "The identity signing keys, active signer first. This is the list webbpulse.identity reads as IDENTITY_SIGNING_KEY_ARNS: the head signs and every element is published in the JWKS. Ordered by active_signing_key and never sorted, because the order is the rotation design rather than presentation."
  value       = local.signing_key_arns
}

output "signing_public_keys_pem" {
  description = "PEM public key of each signing key, in the same order as signing_key_arns. Pass it to the http-api module's identity_jwt.signing_public_keys so its Lambda authorizer verifies tokens with no JWKS fetch on a cold start. Read with kms:GetPublicKey at plan time, which ReadOnlyAccess covers through kms:Get*."
  value       = [for i in local.signing_key_order : data.aws_kms_public_key.identity_signing[i].public_key_pem]
}

output "active_signing_key_arn" {
  description = "ARN of the key that signs today, which is the first entry of signing_key_arns."
  value       = local.active_signing_key_arn
}

output "signing_key_ids" {
  description = "Key id of each signing key, indexed as the module created them rather than in signing order. Use signing_key_arns for anything the application reads."
  value       = [for k in aws_kms_key.identity_signing : k.key_id]
}

output "signing_key_alias" {
  description = "Alias of the active identity signing key, alias/<name_prefix>-identity-signing, or null when create_signing_key_alias is false. KMS accepts an alias anywhere it accepts a key id for Sign and GetPublicKey, and it is a pure function of name_prefix, so passing it to a consumer closes a dependency loop with a string rather than a resource reference."
  value       = one(aws_kms_alias.identity_signing[*].name)
}

output "signing_key_alias_arn" {
  description = "ARN of the signing key alias, null when the alias is not created."
  value       = one(aws_kms_alias.identity_signing[*].arn)
}

output "signing_policy_json" {
  description = "IAM policy document granting kms:Sign and kms:GetPublicKey on every signing key this module owns. Already attached to identity_role_name when that is set; this output is for a consumer composing one inline policy out of several statements or attaching it to a role the module was not told about."
  value       = local.signing_policy_json
}

output "mfa_encryption_key_arn" {
  description = "ARN of the symmetric KMS key TOTP seeds are sealed under, which is what the package reads as IDENTITY_DATA_KEY_ARN. The key this module created, or mfa_encryption_key_arn when a consumer supplied its own, or null when neither exists. Null is the signal that TOTP enrolment will refuse: EnvelopeCipher will not construct without a key id."
  value       = local.mfa_key_arn
}

output "mfa_encryption_key_id" {
  description = "Key id of the MFA envelope key, null when the module did not create one. Use mfa_encryption_key_arn for anything the application reads or an IAM policy names."
  value       = one(aws_kms_key.identity_mfa[*].key_id)
}

output "mfa_encryption_key_alias" {
  description = "Alias of the MFA envelope key, alias/<name_prefix>-identity-mfa, or null when the key or the alias is not created. KMS accepts an alias anywhere it accepts a key id for GenerateDataKey and Decrypt, and it is a pure function of name_prefix, so passing it to a consumer takes no resource reference."
  value       = one(aws_kms_alias.identity_mfa[*].name)
}

output "mfa_encryption_key_alias_arn" {
  description = "ARN of the MFA envelope key alias, null when the alias is not created. An alias ARN is not usable as an IAM policy resource: name mfa_encryption_key_arn there instead."
  value       = one(aws_kms_alias.identity_mfa[*].arn)
}

output "mfa_policy_json" {
  description = "IAM policy document granting kms:GenerateDataKey and kms:Decrypt on the MFA envelope key, conditioned on the encryption context purpose. Null when there is no key. Already attached to identity_role_name when that is set; this output is for a consumer composing one inline policy out of several statements or attaching it to a role the module was not told about."
  value       = local.mfa_key_exists ? local.mfa_policy_json : null
}

output "table_names" {
  description = "Logical key to full table name. This is the map an application passes to its Lambda so the code never rebuilds a table name from a prefix. The keys are the package's logical names, so table_names[\"refresh-tokens\"] is what webbpulse.dynamodb.table_name resolves to."
  value       = { for key, table in aws_dynamodb_table.this : key => table.name }
}

output "table_arns" {
  description = "Logical key to table ARN."
  value       = { for key, table in aws_dynamodb_table.this : key => table.arn }
}

output "table_arns_list" {
  description = "Every table ARN as a list, sorted by table key, ready to drop into an IAM policy resource list."
  value       = local.table_arns_list
}

output "tables" {
  description = "Logical key to { name, arn, id }, for a consumer that needs more than one attribute of a table without a second lookup."
  value = {
    for key, table in aws_dynamodb_table.this : key => {
      name = table.name
      arn  = table.arn
      id   = table.id
    }
  }
}

output "table_policy_json" {
  description = "IAM policy document granting table_policy_actions on every table this module created and on their indexes. Already attached to identity_role_name when that is set. The index wildcard is included because three flows Query a named index: the refresh token family revocation reads family_id-generation-index, the passkey login lookup reads credential_id-index and listing a user's OAuth links reads user_id-index."
  value       = local.table_policy_json
}

output "authorizer_id" {
  description = "Id of the JWT authorizer, null when http_api_id was not given. Attach it to the routes that require a token, either as the http-api module's per-route authorizer_id or on a standalone aws_apigatewayv2_route. It is deliberately not attached to anything here: a route naming this authorizer must be created after it while the discovery routes must be created before it, and one for_each cannot express both."
  value       = one(aws_apigatewayv2_authorizer.identity_jwt[*].id)
}

output "authorizer_name" {
  description = "Name of the JWT authorizer, null when it was not created."
  value       = one(aws_apigatewayv2_authorizer.identity_jwt[*].name)
}

output "identity_environment" {
  description = <<-EOT
    The IDENTITY_ environment variables that follow from this module's own resources, ready to
    merge into the identity function's environment:

      IDENTITY_ISSUER, IDENTITY_AUDIENCE, IDENTITY_SIGNING_KEY_ARNS (a JSON array, active signer
      first), IDENTITY_COOKIE_DOMAIN, IDENTITY_RP_ID, IDENTITY_REFRESH_USER_INDEX when the
      refresh-tokens table carries a user_id index, and, when an MFA envelope key exists,
      IDENTITY_DATA_KEY_ARN.

    Product strings this module owns no resource for (IDENTITY_ENVIRONMENT, IDENTITY_RP_NAME,
    IDENTITY_PRODUCT_NAME, IDENTITY_SUPPORT_EMAIL, IDENTITY_FRONTEND_BASE_URL) are not included;
    merge this map first so a product override wins.
  EOT

  value = local.identity_environment
}

output "issuer" {
  description = "The issuer, echoed back so a consumer can read it from one place. Byte identical to the iss claim, to the issuer member of the discovery document, and to the authorizer's configured issuer."
  value       = var.issuer
}

output "audience" {
  description = "The audience, echoed back. Byte identical to the aud claim the identity function stamps and to what the authorizer requires."
  value       = var.audience
}

output "additional_table_grant_policy_json" {
  description = "Grant name to the IAM policy document attached to that grant's role, covering the named tables and their indexes. Already attached; this output is for a consumer composing one inline policy out of several statements, and for a reviewer reading what an apply granted without decoding state."
  value       = local.additional_grant_policy_json
}

output "refresh_user_index_name" {
  description = "Name of the refresh-tokens index keyed by user_id, or null when the configured refresh-tokens table carries no such index. This is the string webbpulse.identity reads as IDENTITY_REFRESH_USER_INDEX, and it is already merged into identity_environment. Revoking every other session on a password change queries it, so a consumer that overrides tables and drops the index leaves those sessions signed in."
  value       = local.refresh_user_index_name
}

output "users_stream_event_source_mapping_uuid" {
  description = "UUID of the event source mapping reading the users table stream, null when users_stream_enabled is false. It is what the Lambda console and the UpdateEventSourceMapping call identify the mapping by, and it is the handle for pausing the purge without destroying it."
  value       = one(aws_lambda_event_source_mapping.users_purge[*].uuid)
}

output "users_stream_function_name" {
  description = "The target the users stream mapping invokes, as passed to it: identity_function_name, with :identity_function_qualifier appended when that is set. Null when users_stream_enabled is false."
  value       = var.users_stream_enabled ? local.users_stream_function_name : null
}

output "users_stream_event_source_mapping_function_arn" {
  description = "ARN of the function or alias the users stream mapping invokes, as Lambda resolved it, null when users_stream_enabled is false. A qualified ARN here confirms the mapping follows an alias rather than the unqualified function."
  value       = one(aws_lambda_event_source_mapping.users_purge[*].function_arn)
}

output "users_stream_policy_json" {
  description = "IAM policy document granting the four dynamodb stream read actions on the users table stream, null when users_stream_enabled is false. Already attached when attach_role_policies is true, to the additional_identity_roles entry that sets users_stream or otherwise to identity_role_name; this output is for a consumer composing one inline policy out of several statements or attaching it to a role the module was not told about."
  value       = local.users_stream_policy_json
}

output "oauth_server_enabled" {
  description = "Whether the OAuth 2.1 authorization server tables exist, echoed back so a consumer branching on the same switch reads it from one place."
  value       = var.oauth_server_enabled
}

output "oauth_server_table_names" {
  description = "Logical key to full table name for the three authorization server tables only, empty when oauth_server_enabled is false. They are also in table_names; this is the subset a product hands to OAuthServerStores without picking them out of the full map."
  value       = local.oauth_server_table_names
}

output "consent_user_index_name" {
  description = "Name of the oauth-consents index keyed by user_id, null when the server is off or the configured table carries no such index. DynamoConsentStore takes it as user_index and defaults to CONSENT_USER_INDEX, which is the same string; listing a user's grants queries it, so a consumer that overrides oauth_server_tables and drops the index leaves the consent page unable to answer."
  value       = local.consent_user_index_name
}

output "api_keys_table_enabled" {
  description = "Whether the api-keys table exists, echoed back."
  value       = var.api_keys_table_enabled
}

output "api_keys_table_name" {
  description = "Full name of the api-keys table, null when api_keys_table_enabled is false. Also in table_names under api_keys_table_key."
  value       = local.api_keys_table_name
}

output "api_keys_user_index_name" {
  description = "Name of the api-keys index keyed by user_id, null when the table is off or carries no such index. This is API_KEY_USER_INDEX in webbpulse.identity.api_keys, which listing and purging one user's keys queries by that constant rather than through the environment."
  value       = local.api_keys_user_index_name
}

output "api_keys_tenant_index_name" {
  description = "Name of the api-keys index keyed by tenant_id, null when the table is off or carries no such index. This is API_KEY_TENANT_INDEX, which a multi-tenant admin page listing every key in a workspace queries; without it that listing is a table scan."
  value       = local.api_keys_tenant_index_name
}

output "share_tokens_table_enabled" {
  description = "Whether the share-tokens table exists, echoed back."
  value       = var.share_tokens_table_enabled
}

output "share_tokens_table_name" {
  description = "Full name of the share-tokens table, null when share_tokens_table_enabled is false. Also in table_names under share_tokens_table_key."
  value       = local.share_tokens_table_name
}

output "share_tokens_tenant_index_name" {
  description = "Name of the share-tokens index keyed by tenant_id and ranged on created_at, null when the table is off or carries no such index. This is SHARE_TOKEN_TENANT_INDEX in webbpulse.identity.share_tokens, which listing or purging one tenant's shares queries by that constant rather than through the environment; the token_hash partition cannot answer that listing on its own."
  value       = local.share_tokens_tenant_index_name
}

output "share_tokens_target_index_name" {
  description = "Name of the share-tokens index keyed by tenant_id and ranged on target_key, null when the table is off or carries no such index. This is SHARE_TOKEN_TARGET_INDEX in webbpulse.identity.share_tokens, which answers every share token on one target by that constant rather than through the environment; the tenant index would make that question a scan of the tenant's shares."
  value       = local.share_tokens_target_index_name
}

output "device_grant_enabled" {
  description = "Whether the device authorization grant tables exist, echoed back so a consumer branching on the same switch reads it from one place."
  value       = var.device_grant_enabled
}

output "device_grant_table_names" {
  description = "Logical key to full table name for the device-codes and device-grants tables only, empty when device_grant_enabled is false. They are also in table_names; dynamo_device_grant_stores in webbpulse.identity resolves both from the prefix by the same <prefix>-<logical> rule."
  value       = local.device_grant_table_names
}

output "device_code_user_code_index_name" {
  description = "Name of the device-codes index keyed by user_code_hash, null when the grant is off or the table carries no such index. This is DEVICE_CODE_USER_CODE_INDEX in webbpulse.identity.device_grant_storage, which the approval page queries to find the request a typed user code names."
  value       = local.device_code_user_code_index_name
}

output "device_grant_user_index_name" {
  description = "Name of the device-grants index keyed by user_id, null when the grant is off or the table carries no such index. This is DEVICE_GRANT_USER_INDEX, which listing and revoking one user's device sessions queries."
  value       = local.device_grant_user_index_name
}
