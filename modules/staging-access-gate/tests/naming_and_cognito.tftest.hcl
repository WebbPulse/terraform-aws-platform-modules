variables {
  name           = "example-staging"
  cookie_domain  = "staging.example.com"
  site_host      = "www.staging.example.com"
  allowed_emails = ["owner@example.com"]
}

provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_data {
  target = data.aws_partition.current
  values = {
    partition = "aws"
  }
}

run "every_resource_is_named_from_the_one_name_input" {
  command = plan

  assert {
    condition     = aws_cognito_user_pool.this.name == "example-staging-access-gate"
    error_message = "The user pool must be named <name>-access-gate so two gates in one account, for two applications, never collide on a name."
  }

  assert {
    condition     = aws_cognito_user_pool_domain.this.domain == "example-staging-gate"
    error_message = "The hosted UI domain prefix must be <name>-gate. It is globally unique across all of Cognito in the region, so it has to be derived from the application prefix rather than a fixed string."
  }

  assert {
    condition     = aws_lambda_function.login.function_name == "example-staging-access-gate-login" && aws_lambda_function.authorizer.function_name == "example-staging-access-gate-authorizer" && aws_lambda_function.keygen.function_name == "example-staging-access-gate-keygen"
    error_message = "Both Lambdas must be named from name, because the login function name is an output consumers grant invoke on and the authorizer name is how a responder finds the right logs."
  }

  assert {
    condition     = aws_cloudwatch_log_group.login.name == "/aws/lambda/example-staging-access-gate-login" && aws_cloudwatch_log_group.authorizer.name == "/aws/lambda/example-staging-access-gate-authorizer"
    error_message = "Each log group name must be /aws/lambda/ plus the exact function name. Lambda writes to that path and no other, so a mismatch means the module manages an empty group while the real logs are created with never expiring retention."
  }

  assert {
    condition     = local.signing_key_parameter_name == "/example-staging/access-gate/signing-private-key" && jsondecode(aws_lambda_invocation.keygen.input).parameter_name == "/example-staging/access-gate/signing-private-key" && aws_ssm_parameter.origin_verify.name == "/example-staging/access-gate/origin-verify"
    error_message = "Both parameters must live under /<name>/access-gate/, which is the prefix the Lambda role policies are written against and the prefix a second application's gate cannot reach."
  }

  assert {
    condition     = aws_cloudfront_key_group.signing.name == "example-staging-access-gate" && aws_cloudfront_public_key.signing.name_prefix == "example-staging-access-gate-"
    error_message = "The key group and public key must be named from name: CloudFront requires both names to be unique per account, so a fixed name would let one staging environment break another. The public key takes a prefix so a rotation can create the new key before it deletes the old one."
  }

  assert {
    condition     = aws_cloudfront_function.gate.name == "example-staging-access-gate"
    error_message = "The viewer-request function name must be derived from name, since CloudFront function names are account unique and the consuming distribution references this one by ARN."
  }
}

run "no_gate_secret_reaches_state_or_plan" {
  command = plan

  assert {
    condition     = aws_ssm_parameter.origin_verify.type == "SecureString"
    error_message = "The origin verification value must be a SecureString: it admits a direct caller to the API without a session."
  }

  assert {
    condition     = aws_ssm_parameter.origin_verify.value_wo == null
    error_message = "The origin verification value must be written only through value_wo, which Terraform never records in plan or state."
  }

  assert {
    condition     = aws_ssm_parameter.origin_verify.value_wo_version == 1
    error_message = "value_wo_version must default to 1, so the first apply writes the value once and later applies leave it alone."
  }

  assert {
    condition     = aws_cognito_user_pool_client.login.generate_secret == false
    error_message = "The login client must be a public client with PKCE. A client secret is stored in state by the Cognito provider, which is the leak PLAT-618 closes."
  }

  assert {
    condition     = jsondecode(aws_lambda_invocation.keygen.input) == { parameter_name = "/example-staging/access-gate/signing-private-key" }
    error_message = "The keygen invocation input must name the parameter and carry nothing else: whatever goes in the input is stored in state."
  }

  assert {
    condition     = aws_lambda_invocation.keygen.triggers == tomap({ signing_key_version = "1", parameter_name = "/example-staging/access-gate/signing-private-key" })
    error_message = "The keygen invocation must re-run when signing_key_version or the parameter changes, and only then."
  }
}

run "the_version_inputs_drive_rotation" {
  command = plan

  variables {
    origin_verify_version = 3
    signing_key_version   = 2
  }

  assert {
    condition     = aws_ssm_parameter.origin_verify.value_wo_version == 3
    error_message = "value_wo_version must track origin_verify_version, which is the only way to write a new origin verification value."
  }

  assert {
    condition     = aws_lambda_invocation.keygen.triggers.signing_key_version == "2"
    error_message = "A signing_key_version bump must change the keygen triggers, which replaces the invocation and generates a new key pair."
  }
}

run "a_fractional_signing_key_version_is_rejected" {
  command = plan

  variables {
    signing_key_version = 1.5
  }

  expect_failures = [var.signing_key_version]
}

run "a_zero_origin_verify_version_is_rejected" {
  command = plan

  variables {
    origin_verify_version = 0
  }

  expect_failures = [var.origin_verify_version]
}

run "the_cookie_signing_material_is_published_without_publishing_the_key" {
  command = plan

  override_resource {
    target          = aws_cloudfront_public_key.signing
    override_during = plan
    values = {
      id = "K1EXAMPLEPUBKEY"
    }
  }

  assert {
    condition     = output.signing_key_ssm_parameter_name == "/example-staging/access-gate/signing-private-key"
    error_message = "The e2e suite reads the signing key from this parameter to mint its own session cookies, so the name must be an output rather than a path the caller rebuilds from the naming convention and silently gets wrong."
  }

  assert {
    condition     = output.signing_key_ssm_parameter_name == jsondecode(aws_lambda_invocation.keygen.input).parameter_name
    error_message = "The output must be the parameter the keygen Lambda writes, so a consumer can never be granted ssm:GetParameter on a path nothing writes."
  }

  assert {
    condition     = output.signing_key_ssm_parameter_arn == "arn:aws:ssm:us-west-2:123456789012:parameter/example-staging/access-gate/signing-private-key"
    error_message = "The ARN is what a consumer writes into the e2e role's ssm:GetParameter statement, so it must be the ARN of the parameter the keygen Lambda writes. Neither it nor the name is sensitive and neither is marked so; marking them would force a consumer to launder them through a sensitive value to build an IAM policy."
  }

  assert {
    condition     = output.signing_key_pair_id == "K1EXAMPLEPUBKEY"
    error_message = "The key pair id goes in the CloudFront-Key-Pair-Id cookie, and CloudFront rejects a cookie set naming any other key, so it must come from the public key resource this module created rather than be looked up by hand."
  }

  assert {
    condition     = output.cookie_domain == "staging.example.com"
    error_message = "The signed policy covers https://*<cookie_domain>/* and the cookies are scoped to the same domain, so the module echoes it back and anything minting cookies uses one value rather than two that can drift apart."
  }

  assert {
    condition     = output.cookie_domain == var.cookie_domain
    error_message = "The echo must be the input unmodified: a normalised or decorated value here would produce a policy resource the signature does not match and every minted cookie would fail CloudFront's check."
  }
}

run "the_user_pool_is_invite_only_and_cannot_be_signed_up_to" {
  command = plan

  assert {
    condition     = aws_cognito_user_pool.this.admin_create_user_config[0].allow_admin_create_user_only
    error_message = "Self sign-up must be off. The gate exists to keep an unreleased staging site private, and a pool anyone can register with is not a gate at all."
  }

  assert {
    condition     = tolist(aws_cognito_user_pool.this.username_attributes) == tolist(["email"])
    error_message = "The username must be the email address, because allowed_emails is the allow list and the login handler matches the id token's email claim against it."
  }

  assert {
    condition     = aws_cognito_user_pool.this.password_policy[0].minimum_length >= 12
    error_message = "A twelve character minimum is the floor here: these accounts are the only thing standing between the public internet and an unreleased site."
  }

  assert {
    condition     = aws_cognito_user_pool_client.login.prevent_user_existence_errors == "ENABLED"
    error_message = "User existence errors must be suppressed so the hosted UI cannot be used to enumerate which addresses have staging access."
  }

  assert {
    condition     = aws_cognito_user_pool_client.login.generate_secret == false
    error_message = "The app client must be public and bound by PKCE. A client secret would be stored in Terraform state; and the session cookie comes only from the login Lambda, which checks the id token audience and the allow list, so knowing the client id gets a caller nothing."
  }

  assert {
    condition     = tolist(aws_cognito_user_pool_client.login.allowed_oauth_flows) == tolist(["code"])
    error_message = "Only the authorization code flow may be allowed: the implicit flow would put tokens in the URL fragment where the browser history and any redirect logging keeps them."
  }

  assert {
    condition     = aws_cognito_user_pool.this.mfa_configuration == "OPTIONAL" && one(aws_cognito_user_pool.this.software_token_mfa_configuration).enabled
    error_message = "mfa_configuration defaults to OPTIONAL with the software token factor enabled, so a user who registers an authenticator is challenged for it, and Cognito rejects OPTIONAL without an enabled factor."
  }
}

run "turning_mfa_off_renders_no_software_token_factor" {
  command = plan

  variables {
    mfa_configuration = "OFF"
  }

  assert {
    condition     = aws_cognito_user_pool.this.mfa_configuration == "OFF" && length(aws_cognito_user_pool.this.software_token_mfa_configuration) == 0
    error_message = "With MFA OFF no software token block may be rendered, because Cognito rejects a pool that configures a factor it does not use."
  }
}

run "turning_mfa_on_enables_the_software_token_factor" {
  command = plan

  variables {
    mfa_configuration = "ON"
  }

  assert {
    condition     = aws_cognito_user_pool.this.mfa_configuration == "ON"
    error_message = "mfa_configuration must reach the pool so an environment holding anything sensitive can require a second factor."
  }

  assert {
    condition     = one(aws_cognito_user_pool.this.software_token_mfa_configuration).enabled
    error_message = "Setting MFA to ON without enabling a factor would leave every user unable to complete sign-in, so the software token factor must be enabled alongside it."
  }
}

run "one_cognito_user_is_created_per_allowed_email_case_folded" {
  command = plan

  variables {
    allowed_emails = ["Owner@Example.com", "second@example.com"]
  }

  assert {
    condition     = length(aws_cognito_user.allowed) == 2
    error_message = "Every address in allowed_emails must become a user: the pool is invite only, so an address with no user is an address that can never sign in."
  }

  assert {
    condition     = aws_cognito_user.allowed["owner@example.com"].username == "owner@example.com"
    error_message = "Usernames must be lower cased. Cognito treats the username as case sensitive while people type their address however they like, so an invitation to Owner@Example.com would leave owner@example.com locked out."
  }

  assert {
    condition     = aws_cognito_user.allowed["owner@example.com"].attributes["email_verified"] == "true"
    error_message = "The email must be pre-verified: the address is what the invitation was sent to, and leaving it unverified adds a verification step the invited user cannot complete."
  }

  assert {
    condition     = aws_cognito_user.allowed["second@example.com"].username == "second@example.com"
    error_message = "A second address must get its own user keyed on the folded address, since the resource is indexed by that string and two entries differing only in case would collide on one Cognito username."
  }
}

run "the_callback_and_logout_urls_cover_every_host_the_distribution_serves" {
  command = plan

  variables {
    additional_hosts = ["staging.example.com"]
  }

  assert {
    condition     = aws_cognito_user_pool_client.login.callback_urls == toset(["https://www.staging.example.com/_auth/callback", "https://staging.example.com/_auth/callback"])
    error_message = "Both consumers serve an apex and a www host from one distribution, and Cognito refuses a redirect_uri that is not registered exactly, so every host must have a callback URL built from the auth prefix."
  }

  assert {
    condition     = aws_cognito_user_pool_client.login.logout_urls == toset(["https://www.staging.example.com/_auth/logged-out", "https://staging.example.com/_auth/logged-out"])
    error_message = "Every host needs a logout URL too, otherwise signing out from the apex lands on a Cognito error page instead of the site."
  }

  assert {
    condition     = length(aws_cognito_user_pool_client.login.callback_urls) == 2
    error_message = "Exactly one callback URL per host must be registered. A duplicate would be harmless but a missing one is a redirect_uri mismatch error the viewer can do nothing about."
  }
}

run "no_invite_template_carries_the_temporary_password_placeholder" {
  command = plan

  assert {
    condition     = length(aws_cognito_user_pool.this.admin_create_user_config[0].invite_message_template) == 0
    error_message = "The pool must set no invitation template. Cognito requires {####} in one, and {####} is the temporary password, so any invitation template is a password sent in plaintext email (PLAT-597)."
  }

  assert {
    condition = alltrue(flatten([
      for t in aws_cognito_user_pool.this.admin_create_user_config[0].invite_message_template : [
        for m in [t.email_subject, t.email_message, t.sms_message] : !strcontains(coalesce(m, ""), "{####}")
      ]
    ]))
    error_message = "No invitation template may contain the {####} temporary password placeholder (PLAT-597)."
  }
}

run "every_user_is_created_without_an_invitation" {
  command = plan

  variables {
    allowed_emails = ["owner@example.com", "second@example.com"]
  }

  assert {
    condition     = alltrue([for u in aws_cognito_user.allowed : u.message_action == "SUPPRESS"])
    error_message = "Every gate user must be created with message_action SUPPRESS so Cognito never sends its default invitation, which carries the temporary password in plaintext (PLAT-597)."
  }

  assert {
    condition     = alltrue([for u in aws_cognito_user.allowed : u.temporary_password == null])
    error_message = "No user may be given a temporary password: a temporary password leaves the user in FORCE_CHANGE_PASSWORD, where the forgot-password code flow is refused."
  }
}

run "no_user_password_is_planned_or_stored" {
  command = plan

  variables {
    allowed_emails = ["Owner@Example.com", "second@example.com"]
  }

  assert {
    condition     = alltrue([for u in aws_cognito_user.allowed : u.password == null && u.temporary_password == null])
    error_message = "No gate user may carry a password or temporary password in the plan: either one is written to Terraform state (PLAT-597, SEC-56)."
  }

  assert {
    condition     = toset(keys(aws_lambda_invocation.confirm)) == toset(keys(aws_cognito_user.allowed)) && toset(keys(aws_lambda_invocation.confirm)) == toset(["owner@example.com", "second@example.com"])
    error_message = "Each user needs one confirm invocation keyed on the folded address. It moves the user to CONFIRMED, which the forgot-password code flow requires, with a password generated inside the Lambda."
  }

  assert {
    condition     = alltrue([for i in aws_lambda_invocation.confirm : i.function_name == "example-staging-access-gate-confirm"])
    error_message = "Every confirm invocation must call the module's own confirm Lambda."
  }

  assert {
    condition     = length(aws_lambda_function.confirm.environment) == 0
    error_message = "The confirm Lambda takes no environment, so no secret can be configured into it."
  }

  assert {
    condition     = aws_cognito_user.allowed["owner@example.com"].attributes["email_verified"] == "true"
    error_message = "The email must be verified, because the forgot-password code that sets the first real password is only delivered to a verified address."
  }
}

run "first_sign_in_recovers_through_the_verified_email" {
  command = plan

  assert {
    condition     = one(aws_cognito_user_pool.this.account_recovery_setting[0].recovery_mechanism).name == "verified_email"
    error_message = "Account recovery must go to the verified email: it is how a new user sets the first password, with a single-use code Cognito emails on request from the hosted UI."
  }
}

run "legacy_invite_inputs_still_plan_but_never_reach_the_pool" {
  command = plan

  variables {
    invite_login_url     = "https://www.staging.example.com/welcome"
    invite_email_subject = "Welcome to Example"
    invite_email_message = "Sign in at https://www.staging.example.com/ as {username} with {####}."
    invite_sms_message   = "Example: {username} / {####}"
  }

  expect_failures = [check.deprecated_invite_inputs_are_unset]

  assert {
    condition     = length(aws_cognito_user_pool.this.admin_create_user_config[0].invite_message_template) == 0
    error_message = "A caller that still passes invitation copy, {####} included, must plan without error and must not get an invitation template: the inputs are deprecated and ignored."
  }
}

run "a_non_https_invite_login_url_is_rejected" {
  command = plan

  variables {
    invite_login_url = "http://www.staging.example.com/"
  }

  expect_failures = [var.invite_login_url]
}

run "an_invite_sms_over_140_characters_is_rejected" {
  command = plan

  variables {
    invite_sms_message = join("", [for i in range(141) : "x"])
  }

  expect_failures = [var.invite_sms_message]
}

run "a_blank_invite_email_subject_is_rejected" {
  command = plan

  variables {
    invite_email_subject = "   "
  }

  expect_failures = [var.invite_email_subject]
}

run "a_name_containing_cognito_is_rejected" {
  command = plan

  variables {
    name = "example-cognito-staging"
  }

  expect_failures = [var.name]
}

run "a_name_containing_aws_is_rejected" {
  command = plan

  variables {
    name = "example-aws-staging"
  }

  expect_failures = [var.name]
}

run "a_name_with_uppercase_is_rejected" {
  command = plan

  variables {
    name = "Example-Staging"
  }

  expect_failures = [var.name]
}

run "a_cookie_domain_with_a_leading_dot_is_rejected" {
  command = plan

  variables {
    cookie_domain = ".staging.example.com"
    site_host     = "staging.example.com"
  }

  expect_failures = [var.cookie_domain]
}

run "a_cookie_domain_that_is_the_www_host_is_rejected" {
  command = plan

  variables {
    cookie_domain = "www.staging.example.com"
    site_host     = "www.staging.example.com"
  }

  expect_failures = [var.cookie_domain]
}

run "a_site_host_outside_the_cookie_domain_is_rejected" {
  command = plan

  variables {
    site_host = "www.staging.other-example.com"
  }

  expect_failures = [var.site_host]
}

run "an_empty_allowed_emails_list_is_rejected" {
  command = plan

  variables {
    allowed_emails = []
  }

  expect_failures = [var.allowed_emails]
}

run "an_allowed_emails_entry_that_is_not_an_address_is_rejected" {
  command = plan

  variables {
    allowed_emails = ["owner"]
  }

  expect_failures = [var.allowed_emails]
}

run "the_same_address_twice_in_different_cases_is_rejected" {
  command = plan

  variables {
    allowed_emails = ["owner@example.com", "Owner@example.com"]
  }

  expect_failures = [var.allowed_emails]
}

run "an_unknown_mfa_configuration_is_rejected" {
  command = plan

  variables {
    mfa_configuration = "REQUIRED"
  }

  expect_failures = [var.mfa_configuration]
}
