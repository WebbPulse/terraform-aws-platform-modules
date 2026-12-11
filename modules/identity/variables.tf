variable "name_prefix" {
  description = "Prefix put in front of every name this module builds, joined with a hyphen. Usually local.prefix, for example webbpulse-staging, which gives a signing key alias of alias/webbpulse-staging-identity-signing and a table named webbpulse-staging-credentials. The identity package's webbpulse.dynamodb.table_name builds the same \"<prefix>-<logical>\" shape, so this value and the application's table prefix are the same string."
  type        = string

  validation {
    condition     = !endswith(var.name_prefix, "-")
    error_message = "name_prefix must not end with a hyphen: the module already joins it to each name with one."
  }

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,48}$", var.name_prefix))
    error_message = "name_prefix must be lowercase letters, digits and hyphens, starting with a letter or digit."
  }
}

variable "issuer" {
  description = <<-EOT
    The identity issuer, byte for byte. This exact string is three things at once: the `iss` claim
    the token service signs, the `issuer` member of the discovery document, and the `issuer` on the
    JWT authorizer. A mismatch between any two of them presents as every request being denied with
    nothing in any log to say why, and a trailing slash is the classic way to produce one, which is
    why the validation below refuses one.

    It carries the standard's `/api/auth` path, for example
    https://api.staging.webbpulse.com/api/auth. The path is not cosmetic: API Gateway appends
    `/.well-known/openid-configuration` to whatever it is given, so the discovery document has to
    answer under that path rather than at the origin.

    The host has to resolve and serve TLS from outside AWS, because API Gateway fetches the
    discovery document from its own infrastructure at CreateAuthorizer time. An execute-api
    endpoint that has been switched off by disable_execute_api_endpoint cannot serve it.
  EOT

  type = string

  validation {
    condition     = startswith(var.issuer, "https://")
    error_message = "issuer must be an https URL: API Gateway fetches the discovery document over the public internet and will not accept a plaintext issuer."
  }

  validation {
    condition     = !endswith(var.issuer, "/")
    error_message = "issuer must not end with a trailing slash. API Gateway appends /.well-known/openid-configuration to it, and a trailing slash yields a double slash that fetches nothing."
  }
}

variable "audience" {
  description = "The `aud` claim the identity function stamps on every access token, and the audience the JWT authorizer requires. The standard's convention is \"<product>-api\" carrying the environment, for example webbpulse-portfolio-staging-api, so a staging token is not accepted by production."
  type        = string

  validation {
    condition     = length(var.audience) > 0
    error_message = "audience must not be empty: the authorizer matches the token's aud claim against it."
  }
}

variable "registrable_domain" {
  description = <<-EOT
    The registrable domain the refresh cookie and WebAuthn are scoped to, for example
    webbpulse.com or staging.webbpulse.com. It is the registrable domain rather than the API host,
    so `www.` and any future subdomain share credentials.

    This value is close to irreversible. The WebAuthn RP ID is hashed into every credential by the
    authenticator and is immutable for that credential's life, so changing it later invalidates
    every passkey already registered. A passkey registered against staging not working in
    production is correct behaviour rather than a problem.
  EOT

  type = string

  validation {
    condition     = !startswith(var.registrable_domain, "http")
    error_message = "registrable_domain is a bare domain, not a URL: webbpulse.com, not https://webbpulse.com."
  }
}

variable "identity_role_name" {
  description = "Name of the identity Lambda's IAM role, which is what an aws_iam_role_policy takes as its role argument. The module attaches the signing and table policies to it. Usually module.lambda_domain[\"identity\"].role_id. Leave null, with attach_identity_role_policies false, when there is no legacy identity role and additional_identity_roles carries the grants, or with attach_role_policies false to create no role policies at all and attach the policy JSON outputs by hand."
  type        = string
  default     = null

  validation {
    condition     = !(var.attach_role_policies && var.attach_identity_role_policies) || var.identity_role_name != null
    error_message = "attach_role_policies and attach_identity_role_policies are true but identity_role_name is null. Pass the identity Lambda's role name, set attach_identity_role_policies to false when additional_identity_roles carries the grants, or set attach_role_policies to false to create no role policies."
  }
}

variable "attach_role_policies" {
  description = "Set false to create no role policies even when identity_role_name is given. The aws_iam_role_policy resources count off this boolean rather than off identity_role_name, because a consumer usually passes module.lambda_domain[\"identity\"].role_id and that value is unknown at plan time when the role itself is still to be created. An unknown count is not a wrong count: Terraform refuses to plan at all, with Invalid count argument. This input is known at plan time by construction, so the count always is too. Leave it true for the ordinary case and set it false for the one apply that creates the role, then set it back. It cannot be false while users_stream_enabled is true: the event source mapping is created here and Lambda checks the stream grant during the create call, so the mapping can only be ordered behind a grant created here too."
  type        = bool
  default     = true

  validation {
    condition     = var.attach_role_policies || !var.users_stream_enabled
    error_message = "attach_role_policies is false but users_stream_enabled is true. CreateEventSourceMapping checks the function role can read the stream during the create call, and the mapping is created by this module, so it can only be ordered behind a grant this module also creates. Leave attach_role_policies true on the apply that wires the stream, or leave users_stream_enabled false and build the mapping yourself from the users_stream_policy_json output."
  }
}

variable "attach_identity_role_policies" {
  description = "Set false to create no policies on identity_role_name while attach_role_policies still attaches the additional_identity_roles policies. This is for a product whose per-domain identity function is gone and whose lambda-api roles hold the grants, so there is no identity_role_name to pass. Like attach_role_policies it is a plan-time boolean, because identity_role_name != null is unknown at plan time when the role is still to be created. The identity_role_name policies count off attach_role_policies && attach_identity_role_policies. It cannot be false while users_stream_enabled is true unless an additional_identity_roles entry sets users_stream, since the stream read grant would otherwise land on no role."
  type        = bool
  default     = true
  nullable    = false

  validation {
    condition     = var.attach_identity_role_policies || !var.users_stream_enabled || anytrue([for role in values(var.additional_identity_roles) : role.users_stream])
    error_message = "attach_identity_role_policies is false and users_stream_enabled is true, but no additional_identity_roles entry sets users_stream. The stream read grant would land on no role and CreateEventSourceMapping would fail. Set users_stream = true on the entry whose function the mapping targets."
  }
}

variable "identity_role_arn" {
  description = "ARN of the identity Lambda's role, named as the principal in the signing key policy. A KMS key policy names a principal ARN rather than a role name, so this is a separate input from identity_role_name. Leave null to omit the principal statement, which leaves the key reachable only through the account root statement and IAM policies in the account."
  type        = string
  default     = null
}

variable "signing_key_count" {
  description = <<-EOT
    How many identity signing keys exist, one to four. One is the steady state; a second is a
    rotation in progress.

    Rotation in this design is by adding a key and serving both through an overlap, never by
    mutating one. The `kid` is the base64url SHA-256 of the DER SubjectPublicKeyInfo, so it is a
    function of the key material itself: rotating material behind a single key id changes what
    GetPublicKey returns, the derived `kid` follows it, and every already-issued token then
    references a `kid` the JWKS no longer serves. That is why aws_kms_key automatic rotation stays
    off and why this is a count rather than a flag.

    Raising this adds a key. Lowering it schedules one for deletion, and the deletion window is the
    last chance to notice that an already-issued token still references it, which is the one
    mistake in this design with no recovery. Never lower it in the same change that raises it.
  EOT

  type    = number
  default = 1

  validation {
    condition     = var.signing_key_count >= 1 && var.signing_key_count <= 4 && floor(var.signing_key_count) == var.signing_key_count
    error_message = "signing_key_count must be a whole number from 1 to 4. One key is the steady state and a second is a rotation in progress; more than four is not a rotation, it is a mistake."
  }
}

variable "active_signing_key" {
  description = <<-EOT
    Which key signs, as a zero based index into the keys the module creates. It decides the order
    of the signing_key_arns output, which is what the package reads: the head of that list signs
    and every element is published in the JWKS.

    A rotation is therefore two applies rather than one. Raise signing_key_count to add the new key
    and deploy, so the JWKS publishes both while the old one still signs; then move
    active_signing_key to the new index and deploy, so the new key signs and the old one stays
    published for long enough that every token it signed has expired. Promoting in the same apply
    that creates the key would sign with a key no verifier has fetched yet.
  EOT

  type    = number
  default = 0

  validation {
    condition     = var.active_signing_key >= 0 && floor(var.active_signing_key) == var.active_signing_key
    error_message = "active_signing_key must be a whole number of zero or more."
  }

  validation {
    condition     = var.active_signing_key < var.signing_key_count
    error_message = "active_signing_key must index a key that exists: it is zero based, so with signing_key_count = 2 the only valid values are 0 and 1."
  }
}

variable "signing_key_spec" {
  description = "Key spec for the signing keys. RSA_2048 is the only value the HTTP API JWT authorizer can verify: its token validation workflow says \"Currently, only RSA-based algorithms are supported\", which is what rules out ES256 and forces RS256. 2048 rather than 4096 because a larger key means a larger signature and a slower, more expensive kms:Sign on the hot path of every login and every refresh, for no benefit any verifier can see."
  type        = string
  default     = "RSA_2048"

  validation {
    condition     = contains(["RSA_2048", "RSA_3072", "RSA_4096"], var.signing_key_spec)
    error_message = "signing_key_spec must be an RSA spec: RSA_2048, RSA_3072 or RSA_4096. The HTTP API JWT authorizer verifies RSA signatures only, so an ECC spec produces a key no authorizer can use."
  }
}

variable "signing_key_deletion_window_in_days" {
  description = "Waiting period before KMS actually deletes a key removed from the list. The 30 day maximum rather than the 7 day floor: dropping a key an already-issued token still references is the one mistake in this design with no recovery, and the waiting period is the last chance to notice."
  type        = number
  default     = 30

  validation {
    condition     = var.signing_key_deletion_window_in_days >= 7 && var.signing_key_deletion_window_in_days <= 30
    error_message = "signing_key_deletion_window_in_days must be between 7 and 30, which is the range KMS accepts."
  }
}

variable "signing_key_policy_json" {
  description = "A complete KMS key policy for the signing keys, replacing the generated one. Leave null for the generated policy: an account root statement plus kms:Sign and kms:GetPublicKey for identity_role_arn. The root statement is not optional in a hand-written replacement either, because without it IAM policies in the account have no effect on the key and the key can become unmanageable."
  type        = string
  default     = null
}

variable "create_signing_key_alias" {
  description = "Create alias/<name_prefix>-identity-signing pointing at the active signing key. The alias is what a caller passes where KMS accepts a key id, and it exists to break the dependency cycle a key ARN would create when the key policy names the Lambda role. An alias is unique per account and region, so turn this off if something else already owns that name."
  type        = bool
  default     = true
}

variable "enable_mfa_encryption_key" {
  description = <<-EOT
    Create the symmetric KMS key that TOTP seeds are sealed under, and grant the identity role
    kms:GenerateDataKey and kms:Decrypt on it.

    On by default, because a TOTP seed is the one identity secret that cannot be hashed. The server
    has to reproduce the code to check it, so unlike a password there is no one-way form and unlike
    a passkey there is no public half: a read of the seed table is a complete compromise of the
    second factor for every user in it. DynamoDB's own encryption at rest is under an AWS owned key
    and is transparent to every principal that can call Query, which is exactly the attacker this
    is about. Sealing the seed under a separate key means reading a usable one needs
    dynamodb:GetItem AND kms:Decrypt with the right encryption context, and every decrypt is a
    CloudTrail event.

    Turn it off only for a product that has TOTP disabled outright, or one supplying its own key
    through mfa_encryption_key_arn. With the key off and no ARN supplied, IDENTITY_DATA_KEY_ARN is
    absent from identity_environment and webbpulse.identity.crypto.EnvelopeCipher refuses to
    construct, so TOTP enrolment fails loudly rather than storing a seed in the clear.
  EOT

  type    = bool
  default = true
}

variable "mfa_encryption_key_arn" {
  description = "An existing symmetric KMS key to seal TOTP seeds under, instead of the one this module would create. Set it together with enable_mfa_encryption_key = false to point the package at a key owned elsewhere. It must be SYMMETRIC_DEFAULT with ENCRYPT_DECRYPT usage, and it must not be a signing key: a key that can both sign tokens and decrypt seeds makes the blast radius of either compromise the whole of both. The module grants the identity role GenerateDataKey and Decrypt on whatever ARN ends up in use, so a supplied key is granted the same way a created one is."
  type        = string
  default     = null

  validation {
    condition     = var.mfa_encryption_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:", var.mfa_encryption_key_arn))
    error_message = "mfa_encryption_key_arn must be a KMS key ARN, not a key id or an alias: the IAM statement names it as a resource and an alias ARN there grants nothing."
  }
}

variable "mfa_encryption_key_deletion_window_in_days" {
  description = "Waiting period before KMS actually deletes the MFA envelope key. The 30 day maximum, for the same reason the signing key takes it: the key is the only thing that can open every stored TOTP seed, and deleting it makes every enrolled second factor permanently unreadable with no way back other than every user re-enrolling."
  type        = number
  default     = 30

  validation {
    condition     = var.mfa_encryption_key_deletion_window_in_days >= 7 && var.mfa_encryption_key_deletion_window_in_days <= 30
    error_message = "mfa_encryption_key_deletion_window_in_days must be between 7 and 30, which is the range KMS accepts."
  }
}

variable "mfa_encryption_key_rotation" {
  description = <<-EOT
    Automatic annual rotation on the MFA envelope key. ON by default, and deliberately the opposite
    of the signing key's setting.

    The two are opposite because the failure modes are opposite. A signing key's `kid` is derived
    from its material, so rotating material behind one key id orphans every already-issued token.
    An envelope key has no such identifier: KMS keeps every previous backing key and picks the right
    one from the wrapped blob, so a data key wrapped last year still decrypts after a rotation with
    nothing to re-encrypt and no seed to re-enrol. Rotation here is free and is what the control
    exists for.
  EOT

  type    = bool
  default = true
}

variable "create_mfa_encryption_key_alias" {
  description = "Create alias/<name_prefix>-identity-mfa pointing at the MFA envelope key. Same purpose as the signing key's alias: a pure function of name_prefix that a consumer can pass where KMS accepts a key id without taking a resource reference. An alias is unique per account and region."
  type        = bool
  default     = true
}

variable "mfa_encryption_key_policy_json" {
  description = "A complete KMS key policy for the MFA envelope key, replacing the generated one. Leave null for the generated policy, which mirrors the signing key's shape: an account root statement plus kms:GenerateDataKey and kms:Decrypt for identity_role_arn, conditioned on the encryption context purpose. The root statement is not optional in a hand-written replacement either, because without it IAM policies in the account have no effect on the key and the key can become unmanageable."
  type        = string
  default     = null
}

variable "mfa_encryption_context_purpose" {
  description = <<-EOT
    The value of the `purpose` half of the encryption context, pinned in both halves of the grant
    as a StringEquals condition on kms:EncryptionContext:purpose. The condition always admits
    "oauth-provider-token" as well, webbpulse.identity.oauth.PROVIDER_TOKEN_PURPOSE, which the
    package sends when it seals a linked provider's refresh token and when purge_user opens one to
    revoke it.

    "totp" is webbpulse.identity.crypto.TOTP_ENCRYPTION_PURPOSE, and the package sends it on every
    GenerateDataKey and every Decrypt of a TOTP seed. Changing it here without changing it there
    produces a key the identity function may not use, presenting as enrolment failing with an
    AccessDenied that names no context.

    The other half of the context, `user_id`, is deliberately NOT pinned: its value is a different
    string for every user, so no fixed condition can express it. What the purpose condition buys is
    that this key cannot be used for anything other than TOTP seeds and provider refresh tokens, so
    a later feature that wants envelope encryption gets its own key rather than quietly widening
    this one.

    Set it to null to omit the condition entirely, for a consumer running a package version that
    sends a different context.
  EOT

  type    = string
  default = "totp"
}

variable "tables" {
  description = <<-EOT
    The identity tables to create, keyed by the logical name the package knows them by. The
    default is the ten tables the identity flows read and write, with the keys, indexes and TTL
    attributes that `webbpulse.identity.storage` and `webbpulse.identity.lockout` define. Those key
    schemas are the package's contract rather than this module's preference: a table whose hash key
    does not match what the store writes fails at request time, not at apply time.

    The shape is the dynamodb-tables module's table object, so a product that wants a further
    identity table adds an entry here in the shape it already knows.

    Set it to {} to create no tables at all, for a consumer whose tables are already created by its
    own dynamodb-tables call and which wants only the key and the authorizer from this module.
  EOT

  type = map(object({
    attributes = list(object({
      name = string
      type = string
    }))
    hash_key  = string
    range_key = optional(string)
    global_secondary_indexes = optional(list(object({
      name               = string
      hash_key           = string
      range_key          = optional(string)
      projection_type    = optional(string, "ALL")
      non_key_attributes = optional(list(string))
    })), [])
    ttl_attribute          = optional(string)
    point_in_time_recovery = optional(bool)
    deletion_protection    = optional(bool)
    tags                   = optional(map(string), {})
  }))

  default = {
    credentials = {
      attributes = [
        { name = "user_id", type = "S" },
        { name = "credential_type", type = "S" },
      ]
      hash_key  = "user_id"
      range_key = "credential_type"
    }

    "refresh-tokens" = {
      attributes = [
        { name = "token_hash", type = "S" },
        { name = "family_id", type = "S" },
        { name = "generation", type = "N" },
        { name = "user_id", type = "S" },
      ]
      hash_key = "token_hash"
      global_secondary_indexes = [
        {
          name      = "family_id-generation-index"
          hash_key  = "family_id"
          range_key = "generation"
        },
        {
          name            = "user_id-family_id-index"
          hash_key        = "user_id"
          range_key       = "family_id"
          projection_type = "KEYS_ONLY"
        },
      ]
      ttl_attribute = "expires_at"
    }

    "identity-tokens" = {
      attributes    = [{ name = "token_hash", type = "S" }]
      hash_key      = "token_hash"
      ttl_attribute = "expires_at"
    }

    "login-attempts" = {
      attributes = [
        { name = "identity_key", type = "S" },
        { name = "attempted_at", type = "S" },
      ]
      hash_key               = "identity_key"
      range_key              = "attempted_at"
      ttl_attribute          = "expires_at"
      point_in_time_recovery = false
    }

    "totp-factors" = {
      attributes = [{ name = "user_id", type = "S" }]
      hash_key   = "user_id"
    }

    "recovery-codes" = {
      attributes = [
        { name = "user_id", type = "S" },
        { name = "code_hash", type = "S" },
      ]
      hash_key  = "user_id"
      range_key = "code_hash"
    }

    passkeys = {
      attributes = [
        { name = "user_id", type = "S" },
        { name = "credential_id", type = "S" },
      ]
      hash_key  = "user_id"
      range_key = "credential_id"
      global_secondary_indexes = [
        {
          name     = "credential_id-index"
          hash_key = "credential_id"
        },
      ]
    }

    "webauthn-challenges" = {
      attributes    = [{ name = "challenge_id", type = "S" }]
      hash_key      = "challenge_id"
      ttl_attribute = "expires_at"
    }

    "oauth-states" = {
      attributes    = [{ name = "state", type = "S" }]
      hash_key      = "state"
      ttl_attribute = "expires_at"
    }

    "oauth-links" = {
      attributes = [
        { name = "provider_subject", type = "S" },
        { name = "user_id", type = "S" },
      ]
      hash_key = "provider_subject"
      global_secondary_indexes = [
        {
          name     = "user_id-index"
          hash_key = "user_id"
        },
      ]
    }
  }

  validation {
    condition = alltrue([
      for t in var.tables : alltrue([for a in t.attributes : contains(["S", "N", "B"], a.type)])
    ])
    error_message = "Every attribute type must be S (string), N (number) or B (binary)."
  }

  validation {
    condition = alltrue([
      for t in var.tables : contains([for a in t.attributes : a.name], t.hash_key)
    ])
    error_message = "Each table's hash_key must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.tables : t.range_key == null || contains([for a in t.attributes : a.name], t.range_key)
    ])
    error_message = "A table's range_key, when set, must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.tables : alltrue([
        for g in t.global_secondary_indexes : contains([for a in t.attributes : a.name], g.hash_key)
        && (g.range_key == null || contains([for a in t.attributes : a.name], g.range_key))
      ])
    ])
    error_message = "Every global secondary index hash_key and range_key must name one of the same table's attributes. DynamoDB rejects an index key that has no attribute definition."
  }

  validation {
    condition = alltrue([
      for t in var.tables : alltrue([
        for g in t.global_secondary_indexes : contains(["ALL", "KEYS_ONLY", "INCLUDE"], g.projection_type)
      ])
    ])
    error_message = "Every global secondary index projection_type must be ALL, KEYS_ONLY or INCLUDE."
  }

  validation {
    condition = alltrue([
      for k in keys(var.tables) : can(regex("^[A-Za-z0-9_.-]{1,255}$", k))
    ])
    error_message = "Table keys may hold only letters, digits, underscores, hyphens and dots, which is what DynamoDB allows in a table name."
  }
}

variable "point_in_time_recovery" {
  description = "Module-wide default for continuous backups on the identity tables. A table whose point_in_time_recovery is null takes this. The credential and refresh token tables hold user state, so this defaults to true rather than to the environment switch the other modules use; login-attempts overrides it to false in the default map."
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "Module-wide default for the DynamoDB deletion protection flag, which makes AWS refuse a DeleteTable call. A table whose deletion_protection is null takes this. Consumers usually pass var.environment == \"production\"."
  type        = bool
  default     = false
}

variable "billing_mode" {
  description = "PAY_PER_REQUEST or PROVISIONED. The identity access patterns are point lookups whose volume tracks sign-ins, which is what on-demand is for, and that is the default."
  type        = string
  default     = "PAY_PER_REQUEST"

  validation {
    condition     = contains(["PAY_PER_REQUEST", "PROVISIONED"], var.billing_mode)
    error_message = "billing_mode must be PAY_PER_REQUEST or PROVISIONED."
  }
}

variable "server_side_encryption" {
  description = "Encrypt the identity tables at rest with a customer managed or AWS managed KMS key instead of the AWS owned key DynamoDB uses by default. null omits the block entirely, which is what a table that never set it has in state; DynamoDB still encrypts, just with the owned key."
  type = object({
    enabled     = bool
    kms_key_arn = optional(string)
  })
  default  = null
  nullable = true
}

variable "table_policy_actions" {
  description = "DynamoDB actions the generated table policy grants the identity role on every table this module creates and on their indexes. The default is the item level set the identity flows use; there is no Scan, because no identity flow scans a table and granting it invites one that does."
  type        = list(string)
  default = [
    "dynamodb:BatchGetItem",
    "dynamodb:BatchWriteItem",
    "dynamodb:DeleteItem",
    "dynamodb:GetItem",
    "dynamodb:PutItem",
    "dynamodb:Query",
    "dynamodb:TransactGetItems",
    "dynamodb:TransactWriteItems",
    "dynamodb:UpdateItem",
  ]

  validation {
    condition     = length(var.table_policy_actions) > 0
    error_message = "table_policy_actions must list at least one action."
  }

  validation {
    condition     = alltrue([for a in var.table_policy_actions : startswith(a, "dynamodb:")])
    error_message = "table_policy_actions must only hold dynamodb: actions. This module's policy grants access to its own tables and nothing else."
  }
}

variable "additional_table_grants" {
  description = <<-EOT
    Extra roles that get a grant on some of this module's tables, keyed by a stable name that
    becomes the inline policy's name on the role. The identity function itself is granted through
    identity_role_name and is not expressed here.

    This exists because a second function sometimes has to write an identity-owned table without
    becoming the identity function. The case that drove it is a users domain whose own routes still
    create an account and change a password: those writes belong in the credentials table, the users
    role is not the identity role, and a consumer cannot express the grant itself without naming
    table ARNs this module owns and hard-coding a resource list that a change to tables would
    silently desynchronise.

    Each entry names a role and the logical table keys it reaches. tables must be keys of var.tables,
    checked at plan time, so a typo or a table this module does not create fails the plan rather than
    producing a policy that grants nothing. actions defaults to table_policy_actions; pass a narrower
    list to give a consumer less than the identity function has, which is the usual reason to use
    this. Every grant covers the named tables and their indexes, the same shape the identity grant
    takes.

    The map key is known at plan time and the role name need not be, which is what lets a consumer
    pass module.lambda_domain["users"].role_id on the apply that also creates that role. A for_each
    over unknown values would be undecidable; a for_each over known keys is not.

        additional_table_grants = {
          users-credentials = {
            role_name = module.lambda_domain["users"].role_id
            tables    = ["credentials"]
            actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
          }
        }
  EOT

  type = map(object({
    role_name = string
    tables    = list(string)
    actions   = optional(list(string))
  }))

  default = {}

  validation {
    condition = alltrue([
      for grant in var.additional_table_grants : length(grant.tables) > 0
    ])
    error_message = "Every entry of additional_table_grants must name at least one table. An empty list would attach an inline policy whose resource list is empty, which AWS refuses."
  }

  validation {
    condition = alltrue(flatten([
      for grant in var.additional_table_grants : [
        for table in grant.tables : contains(
          concat(
            keys(var.tables),
            var.oauth_server_enabled ? keys(var.oauth_server_tables) : [],
            var.api_keys_table_enabled ? [var.api_keys_table_key] : [],
            var.share_tokens_table_enabled ? [var.share_tokens_table_key] : [],
            var.device_grant_enabled ? keys(var.device_grant_tables) : [],
          ),
          table,
        )
      ]
    ]))
    error_message = "Every table named in additional_table_grants must be a table this module creates: a key of var.tables, or an optional table whose flag is on. A name that is not one of them would silently grant nothing."
  }

  validation {
    condition = alltrue([
      for grant in var.additional_table_grants :
      grant.actions == null || length(coalesce(grant.actions, [])) > 0
    ])
    error_message = "An actions list given in additional_table_grants must not be empty. Leave it null to take table_policy_actions."
  }
}

variable "name_tag" {
  description = "Add a Name tag equal to each table's full name, matching the hand-written resources of an estate that carries one. It merges under tags and a table's own tags, so either can override it."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags applied to every resource this module creates, on top of the provider default_tags. Empty is passed to the provider as null so it plans identically to a resource that never set tags."
  type        = map(string)
  default     = {}
}

variable "http_api_id" {
  description = <<-EOT
    Optional API Gateway HTTP API id. When set, a JWT authorizer is created on it validating the
    module's issuer and audience, and its id comes back as the authorizer_id output for the caller
    to attach to routes.

    Leave it null until the discovery document already answers. CreateAuthorizer validates the
    issuer synchronously: API Gateway fetches <issuer>/.well-known/openid-configuration during the
    create call and rejects it with BadRequestException, "Issuer must have a valid discovery
    endpoint ended with '/.well-known/openid-configuration'", when it does not get a discovery
    document back. That is not documented anywhere; it was learned from a failed apply. See
    authorizer_depends_on and the README's ordering section.
  EOT

  type    = string
  default = null
}

variable "authorizer_name" {
  description = "Name of the JWT authorizer. Defaults to \"<name_prefix>-identity-jwt\"."
  type        = string
  default     = null
}

variable "authorizer_identity_sources" {
  description = "Where the authorizer reads the token from. The default is where a bearer token belongs and what every client already sends. API Gateway requires every listed identity source to be present or it answers 401 without evaluating the token."
  type        = list(string)
  default     = ["$request.header.Authorization"]
}

variable "authorizer_audiences" {
  description = "Audiences the authorizer accepts, when more than the module's own audience is needed. Leave null for exactly [audience], which is the usual case. A token's aud claim has to match one entry."
  type        = list(string)
  default     = null
}

variable "authorizer_depends_on" {
  description = <<-EOT
    What must already exist and already answer before the authorizer is created. Pass the values
    that stand for "the two `.well-known` routes exist and the identity function serves them",
    which is usually the whole http-api and Lambda modules, for example
    [module.api, module.lambda_domain].

    This is not tidiness. CreateAuthorizer fetches <issuer>/.well-known/openid-configuration during
    the create call and fails the apply when it does not get a discovery document back, and nothing
    the authorizer references implies that the routes serving it exist. Whole module values are
    coarser than necessary and cost nothing, since both are upstream of this module in every other
    respect anyway.

    Terraform evaluates the count and the keys of a module before its depends_on, so passing an
    unknown value here is fine but passing one to http_api_id is not.
  EOT

  type    = any
  default = []
}

variable "wait_for_discovery_document" {
  description = "Poll <issuer>/.well-known/openid-configuration from wherever Terraform runs, and refuse to create the authorizer until it answers. Only meaningful when http_api_id is set. It needs curl on the machine running Terraform and network reach to the issuer; a consumer without either sets this false and owns the ordering itself, accepting that a create-time failure is then indistinguishable from a real misconfiguration."
  type        = bool
  default     = true
}

variable "discovery_document_attempts" {
  description = "How many one second attempts the discovery poll makes before failing the apply. Sixty is a minute of patience, which is far longer than a cold start and still bounded."
  type        = number
  default     = 60

  validation {
    condition     = var.discovery_document_attempts >= 1 && var.discovery_document_attempts <= 600 && floor(var.discovery_document_attempts) == var.discovery_document_attempts
    error_message = "discovery_document_attempts must be a whole number from 1 to 600."
  }
}

variable "users_stream_enabled" {
  description = <<-EOT
    Plan time known switch for the users stream purge wiring. True creates the event source mapping
    from the users table stream to the identity function, attaches the stream read grant and adds the
    three pass through environment variables. False, the default, creates none of them.

    The counts key off this boolean rather than off users_table_stream_arn because the ARN is
    unknown at plan time whenever the stream is turned on in the same apply that reads it, and
    Terraform refuses to plan an unknown count at all, with Invalid count argument. A boolean the
    consumer writes literally is always known, so a single apply can both enable the table's stream
    and wire the purge.

    users_table_stream_arn and identity_function_name are still required when this is true. They are
    checked at apply time rather than at plan time, so an unknown ARN does not fail the plan.
  EOT

  type    = bool
  default = false
}

variable "users_table_stream_arn" {
  description = <<-EOT
    ARN of the product's users table DynamoDB Stream, which the identity function reads so that a
    hard delete of a user row purges that user's identity rows asynchronously. Read only when
    users_stream_enabled is true, which is the switch the counts key off, and required then.

    The users table is the product's, not this module's: identity owns the credentials, passkeys and
    refresh tokens keyed by a user id but never the user record itself. So the stream ARN arrives as
    a string rather than being derived here, usually module.tables.stream_arns["users"] from the
    dynamodb-tables module with stream_view_type set on that table. KEYS_ONLY is enough, because the
    handler reads only the key of a REMOVE record.

    The stream must exist before the mapping. CreateEventSourceMapping resolves the ARN during the
    create call, so pointing this at a table whose stream is not enabled fails the apply rather than
    waiting.
  EOT

  type    = string
  default = null

  validation {
    condition     = var.users_table_stream_arn == null || can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[^/]+/stream/.+$", coalesce(var.users_table_stream_arn, "")))
    error_message = "users_table_stream_arn must be a DynamoDB stream ARN, which carries a /stream/<label> suffix after the table name. A table ARN has no stream segment and CreateEventSourceMapping rejects it, so pass the table's stream_arn rather than its arn."
  }
}

variable "identity_function_name" {
  description = <<-EOT
    Name or ARN of the Lambda the users table stream is mapped to. Required when users_stream_enabled
    is true and ignored otherwise. This module owns the identity function's grants and environment
    but not the function itself, so the target arrives as a string rather than being created here.

    Any form CreateEventSourceMapping takes works: a bare name such as
    module.lambda_domain["identity"].function_name, an unqualified function ARN, or a qualified
    alias ARN such as the lambda-api module's worker_alias_arn. A qualified target moves with each
    deploy of the alias instead of invoking $LATEST. To qualify a bare name or an unqualified ARN,
    set identity_function_qualifier instead of building the string by hand.
  EOT

  type    = string
  default = null
}

variable "identity_function_qualifier" {
  description = <<-EOT
    Alias or version appended to identity_function_name as name:qualifier, so the users stream
    mapping invokes that alias rather than the unqualified function. Null, the default, leaves the
    target exactly as identity_function_name gives it, so an existing consumer sees no plan change.
    Leave it null when identity_function_name is already a qualified ARN.
  EOT

  type    = string
  default = null

  validation {
    condition     = var.identity_function_qualifier == null || can(regex("^(\\$LATEST|[A-Za-z0-9_-]{1,128})$", coalesce(var.identity_function_qualifier, "-")))
    error_message = "identity_function_qualifier must be an alias name, a version number or $LATEST: up to 128 letters, digits, hyphens and underscores."
  }

  validation {
    condition     = var.identity_function_qualifier == null || !can(regex(":function:[^:]+:[^:]+$", coalesce(var.identity_function_name, "-")))
    error_message = "identity_function_name is already a qualified ARN, so identity_function_qualifier would qualify it twice. Set one or the other."
  }
}

variable "users_stream_lwa_pass_through_enabled" {
  description = <<-EOT
    Whether identity_environment carries AWS_LWA_PASS_THROUGH_PATH alongside the other users stream
    variables. True, the default, keeps today's behaviour, where the stream invokes the API function
    and the Lambda Web Adapter in it posts each batch to users_stream_events_path. Set it false when
    the stream targets a worker that handles events itself rather than through the adapter, such as
    the lambda-api module's worker alias: identity_environment is merged into the API function, and
    pass through there would send any non-HTTP invocation to the purge route. IDENTITY_EVENTS_PATH
    and IDENTITY_USERS_KEY_ATTRIBUTE are emitted either way. Read only when users_stream_enabled is
    true.
  EOT

  type    = bool
  default = true
}

variable "additional_identity_roles" {
  description = <<-EOT
    Further roles that receive the grants identity_role_name receives, keyed by a stable name that
    becomes part of each inline policy name: identity-<key>-tables, identity-<key>-signing,
    identity-<key>-mfa and identity-<key>-users-stream. This is how a product built on the lambda-api
    module grants its <app>-api and <app>-worker roles, typically as { api = { role_name = ... },
    worker = { role_name = ..., users_stream = true, grants = ["tables"] } }. Empty, the default,
    creates nothing.

    Per entry:
      role_name     required, the role name an aws_iam_role_policy takes; may be unknown at plan time
      users_stream  true moves the users stream read grant from identity_role_name to this role, for
                    the role of the function the mapping targets; at most one entry may set it
      grants        which of identity's grants this role gets, any of "tables", "signing" and "mfa";
                    all three by default. "tables" is the table and index grant the users purge
                    needs, "signing" is kms:Sign and kms:GetPublicKey on the signing keys, and "mfa"
                    is the TOTP envelope key grant, which still needs the MFA key to exist. The
                    users stream read grant follows users_stream, not this set

    The policies count off attach_role_policies and the map's keys, both known at plan time, so a
    role_name that is still to be created does not break the plan. They do not depend on
    identity_role_name: set attach_identity_role_policies false and leave identity_role_name null
    when these roles are the only ones that need the grants. The signing and MFA keys need no
    change: their key policies already delegate to IAM through the account root statement, so the
    inline policies alone are enough. Do not repeat identity_role_name here.
  EOT

  type = map(object({
    role_name    = string
    users_stream = optional(bool, false)
    grants       = optional(set(string), ["tables", "signing", "mfa"])
  }))
  default  = {}
  nullable = false

  validation {
    condition     = length([for key, role in var.additional_identity_roles : key if role.users_stream]) <= 1
    error_message = "At most one additional_identity_roles entry may set users_stream. The mapping targets one function, and only that function's role reads the stream."
  }

  validation {
    condition     = alltrue([for key in keys(var.additional_identity_roles) : can(regex("^[A-Za-z0-9_+=,.@-]{1,40}$", key))])
    error_message = "additional_identity_roles keys become part of inline policy names, so each must be 1 to 40 characters of letters, digits and _+=,.@-."
  }

  validation {
    condition = alltrue(flatten([
      for role in values(var.additional_identity_roles) : [
        for grant in role.grants : contains(["tables", "signing", "mfa"], grant)
      ]
    ]))
    error_message = "Each additional_identity_roles grants entry must be one of \"tables\", \"signing\" or \"mfa\"."
  }
}

variable "users_key_attribute" {
  description = "Name of the users table's hash key attribute, which is where the purge handler reads the deleted user's id from dynamodb.Keys on a REMOVE record. Reaches the application as IDENTITY_USERS_KEY_ATTRIBUTE. The package defaults to id when the variable is absent, and this module only emits it alongside the mapping."
  type        = string
  default     = "id"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,255}$", var.users_key_attribute))
    error_message = "users_key_attribute must be a DynamoDB attribute name: 1 to 255 characters of letters, digits, underscore, dot or hyphen."
  }
}

variable "users_stream_batch_size" {
  description = "How many stream records one invocation receives at most. Ten keeps a poison record's blast radius small while still amortising the invocation, and partial failures are reported per record anyway."
  type        = number
  default     = 10

  validation {
    condition     = var.users_stream_batch_size >= 1 && var.users_stream_batch_size <= 1000 && floor(var.users_stream_batch_size) == var.users_stream_batch_size
    error_message = "users_stream_batch_size must be a whole number from 1 to 1000."
  }
}

variable "users_stream_maximum_retry_attempts" {
  description = "How many times a failing record is retried before the mapping drops it. Left unbounded a poison record blocks its shard until the record expires at 24 hours, which stalls every later delete on that shard. Ten attempts with bisection is enough for a transient throttle and short of a stall."
  type        = number
  default     = 10

  validation {
    condition     = var.users_stream_maximum_retry_attempts >= -1 && var.users_stream_maximum_retry_attempts <= 10000 && floor(var.users_stream_maximum_retry_attempts) == var.users_stream_maximum_retry_attempts
    error_message = "users_stream_maximum_retry_attempts must be a whole number from -1 to 10000, where -1 means retry until the record expires."
  }
}

variable "users_stream_starting_position" {
  description = "Where the mapping starts reading, LATEST or TRIM_HORIZON. LATEST is the default because replaying up to 24 hours of pre-existing deletes on a first apply purges rows for users already handled by whatever ran before."
  type        = string
  default     = "LATEST"

  validation {
    condition     = contains(["LATEST", "TRIM_HORIZON"], var.users_stream_starting_position)
    error_message = "users_stream_starting_position must be LATEST or TRIM_HORIZON."
  }
}

variable "users_stream_events_path" {
  description = "Path the Lambda Web Adapter posts a non-HTTP invocation to, which the identity package mounts the purge route on. Reaches the function as both AWS_LWA_PASS_THROUGH_PATH, read by the adapter, and IDENTITY_EVENTS_PATH, read by the application, so the two cannot drift apart."
  type        = string
  default     = "/events"

  validation {
    condition     = startswith(var.users_stream_events_path, "/")
    error_message = "users_stream_events_path must start with a slash: the adapter posts to it as an absolute path."
  }
}

variable "users_stream_batching_window_seconds" {
  description = "How long the mapping waits to fill a batch before invoking. A purge is not latency sensitive and a small window collapses a bulk delete into far fewer invocations, so five seconds trades a delay nobody observes for a cost nobody pays."
  type        = number
  default     = 5

  validation {
    condition     = var.users_stream_batching_window_seconds >= 0 && var.users_stream_batching_window_seconds <= 300 && floor(var.users_stream_batching_window_seconds) == var.users_stream_batching_window_seconds
    error_message = "users_stream_batching_window_seconds must be a whole number from 0 to 300."
  }
}

variable "oauth_server_enabled" {
  description = <<-EOT
    Create the OAuth 2.1 authorization server tables that `webbpulse.identity.oauth_server`
    reads and writes: `oauth-clients`, `authorization-codes` and `oauth-consents`. Off by
    default, so an existing consumer's plan is empty until it turns the server on.

    These are not the social login tables. `oauth-states` and `oauth-links` in the default
    `tables` map are the sign-in side, where the package is an OAuth client against Google and
    GitHub. These three are the server side, where the package issues its own authorization
    codes to an MCP client.

    Turning this on creates the tables and extends the identity role's table grant. The
    environment gains `IDENTITY_MCP_OAUTH_ENABLED` and `IDENTITY_MCP_RESOURCE_URL` only once
    `oauth_server_mcp_resource_url` is also set, and the product must then pass
    `oauth_server_stores` to `build_identity_router`, because the package refuses to boot with
    the flag on and no stores.
  EOT

  type     = bool
  default  = false
  nullable = false
}

variable "oauth_server_tables" {
  description = <<-EOT
    The OAuth 2.1 authorization server tables, keyed by the logical name the package knows them
    by, in the same object shape as `tables`. Created only when `oauth_server_enabled` is true.

    The default is `webbpulse.identity.oauth_server_storage.OAUTH_SERVER_TABLES` written out:
    `oauth-clients` keyed by `client_id` with a TTL on `expires_at`, `authorization-codes` keyed
    by `code_hash` with the same TTL, and `oauth-consents` keyed by `consent_id` with a
    `user_id-index` GSI and deliberately no TTL, because a consent that silently expired would
    send a user back through an authorization screen they cannot predict.

    Override it the way `tables` is overridden, remembering that the key schemas are the
    package's contract: a hash key that does not match what the store writes fails at request
    time rather than at apply time.
  EOT

  type = map(object({
    attributes = list(object({
      name = string
      type = string
    }))
    hash_key  = string
    range_key = optional(string)
    global_secondary_indexes = optional(list(object({
      name               = string
      hash_key           = string
      range_key          = optional(string)
      projection_type    = optional(string, "ALL")
      non_key_attributes = optional(list(string))
    })), [])
    ttl_attribute          = optional(string)
    point_in_time_recovery = optional(bool)
    deletion_protection    = optional(bool)
    tags                   = optional(map(string), {})
  }))

  default = {
    "oauth-clients" = {
      attributes    = [{ name = "client_id", type = "S" }]
      hash_key      = "client_id"
      ttl_attribute = "expires_at"
    }

    "authorization-codes" = {
      attributes             = [{ name = "code_hash", type = "S" }]
      hash_key               = "code_hash"
      ttl_attribute          = "expires_at"
      point_in_time_recovery = false
    }

    "oauth-consents" = {
      attributes = [
        { name = "consent_id", type = "S" },
        { name = "user_id", type = "S" },
      ]
      hash_key = "consent_id"
      global_secondary_indexes = [
        {
          name     = "user_id-index"
          hash_key = "user_id"
        },
      ]
    }
  }

  validation {
    condition = alltrue([
      for t in var.oauth_server_tables : alltrue([for a in t.attributes : contains(["S", "N", "B"], a.type)])
    ])
    error_message = "Every attribute type must be S (string), N (number) or B (binary)."
  }

  validation {
    condition = alltrue([
      for t in var.oauth_server_tables : contains([for a in t.attributes : a.name], t.hash_key)
    ])
    error_message = "Each table's hash_key must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.oauth_server_tables : t.range_key == null || contains([for a in t.attributes : a.name], t.range_key)
    ])
    error_message = "A table's range_key, when set, must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.oauth_server_tables : alltrue([
        for g in t.global_secondary_indexes : contains([for a in t.attributes : a.name], g.hash_key)
        && (g.range_key == null || contains([for a in t.attributes : a.name], g.range_key))
      ])
    ])
    error_message = "Every global secondary index hash_key and range_key must name one of the same table's attributes. DynamoDB rejects an index key that has no attribute definition."
  }

  validation {
    condition = alltrue([
      for t in var.oauth_server_tables : alltrue([
        for g in t.global_secondary_indexes : contains(["ALL", "KEYS_ONLY", "INCLUDE"], g.projection_type)
      ])
    ])
    error_message = "Every global secondary index projection_type must be ALL, KEYS_ONLY or INCLUDE."
  }

  validation {
    condition = alltrue([
      for k in keys(var.oauth_server_tables) : can(regex("^[A-Za-z0-9_.-]{1,255}$", k))
    ])
    error_message = "Table keys may hold only letters, digits, underscores, hyphens and dots, which is what DynamoDB allows in a table name."
  }
}

variable "api_keys_table_enabled" {
  description = <<-EOT
    Create the `api-keys` table that `webbpulse.identity.api_keys` reads and writes, for a
    product that mints `wpk_` API keys for agents and scripts. Off by default, so an existing
    consumer's plan is empty.

    It is separate from `oauth_server_enabled` because the two are independent: a product can
    mint API keys without hosting an MCP server, and an MCP server does not require API keys.
  EOT

  type     = bool
  default  = false
  nullable = false
}

variable "api_keys_table" {
  description = <<-EOT
    The `api-keys` table, in the same object shape as `tables`, created only when
    `api_keys_table_enabled` is true. The default is
    `webbpulse.identity.api_keys.API_KEY_TABLE` written out: hash key `key_hash`, a
    `user_id-created_at-index` GSI listing one user's keys newest last, and a
    `tenant_id-created_at-index` GSI listing one tenant's keys for a multi-tenant admin page.
    No TTL: a key is revoked explicitly, never reclaimed.
  EOT

  type = object({
    attributes = list(object({
      name = string
      type = string
    }))
    hash_key  = string
    range_key = optional(string)
    global_secondary_indexes = optional(list(object({
      name               = string
      hash_key           = string
      range_key          = optional(string)
      projection_type    = optional(string, "ALL")
      non_key_attributes = optional(list(string))
    })), [])
    ttl_attribute          = optional(string)
    point_in_time_recovery = optional(bool)
    deletion_protection    = optional(bool)
    tags                   = optional(map(string), {})
  })

  default = {
    attributes = [
      { name = "key_hash", type = "S" },
      { name = "user_id", type = "S" },
      { name = "tenant_id", type = "S" },
      { name = "created_at", type = "S" },
    ]
    hash_key = "key_hash"
    global_secondary_indexes = [
      {
        name      = "user_id-created_at-index"
        hash_key  = "user_id"
        range_key = "created_at"
      },
      {
        name      = "tenant_id-created_at-index"
        hash_key  = "tenant_id"
        range_key = "created_at"
      },
    ]
  }

  nullable = false

  validation {
    condition     = alltrue([for a in var.api_keys_table.attributes : contains(["S", "N", "B"], a.type)])
    error_message = "Every attribute type must be S (string), N (number) or B (binary)."
  }

  validation {
    condition     = contains([for a in var.api_keys_table.attributes : a.name], var.api_keys_table.hash_key)
    error_message = "api_keys_table.hash_key must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for g in var.api_keys_table.global_secondary_indexes :
      contains([for a in var.api_keys_table.attributes : a.name], g.hash_key)
      && (g.range_key == null || contains([for a in var.api_keys_table.attributes : a.name], g.range_key))
    ])
    error_message = "Every api_keys_table global secondary index hash_key and range_key must name one of that table's attributes."
  }
}

variable "api_keys_table_key" {
  description = "Logical key the api-keys table is created under, which is also its name suffix and its key in table_names. The package resolves \"api-keys\" through webbpulse.dynamodb.table_name, so changing this only makes sense alongside a product that passes the table name explicitly."
  type        = string
  default     = "api-keys"
  nullable    = false

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,255}$", var.api_keys_table_key))
    error_message = "api_keys_table_key may hold only letters, digits, underscores, hyphens and dots."
  }
}

variable "oauth_server_mcp_resource_url" {
  description = <<-EOT
    The canonical URL of this product's MCP resource: the RFC 8707 `resource` a client asks for
    and the `aud` the authorization server binds its tokens to. When it is set and
    `oauth_server_enabled` is true, `identity_environment` carries
    `IDENTITY_MCP_OAUTH_ENABLED = "true"` and `IDENTITY_MCP_RESOURCE_URL`.

    Left null, the tables are created and granted but the environment carries neither, so the
    product mounts the server itself once its composition root is ready to pass
    `oauth_server_stores`. That split is deliberate: the package refuses to boot when the flag
    is on and no stores were passed, so infrastructure that flipped the flag on its own would
    turn a missing product argument into a dead function.
  EOT

  type     = string
  default  = null
  nullable = true

  validation {
    condition     = var.oauth_server_mcp_resource_url == null || can(regex("^https?://", var.oauth_server_mcp_resource_url))
    error_message = "oauth_server_mcp_resource_url must be an absolute http or https URL."
  }

  validation {
    condition     = var.oauth_server_mcp_resource_url == null || !strcontains(var.oauth_server_mcp_resource_url, "#")
    error_message = "oauth_server_mcp_resource_url must carry no fragment. RFC 8707 refuses one, and the package's own settings validation rejects it at startup."
  }

  validation {
    condition     = var.oauth_server_mcp_resource_url == null || var.oauth_server_enabled
    error_message = "oauth_server_mcp_resource_url was given with oauth_server_enabled false. The resource URL names a server whose tables this module would not create, so the identity function would advertise endpoints backed by nothing."
  }
}

variable "share_tokens_table_enabled" {
  description = <<-EOT
    Create the `share-tokens` table that `webbpulse.identity.share_tokens` reads and writes, for
    a product that mints `wps_` tokens behind public read only share links. Off by default, so an
    existing consumer's plan is empty.

    It is independent of `api_keys_table_enabled` and `oauth_server_enabled`. A share token is the
    third credential kind beside a session JWT and an API key: holding it is the entire
    authorization, there is no account behind it, and it grants exactly what its stored row says.
  EOT

  type     = bool
  default  = false
  nullable = false
}

variable "share_tokens_table" {
  description = <<-EOT
    The `share-tokens` table, in the same object shape as `tables`, created only when
    `share_tokens_table_enabled` is true. The default is
    `webbpulse.identity.share_tokens.SHARE_TOKEN_TABLE` written out: hash key `token_hash`, a
    `tenant_id-created_at-index` GSI listing one tenant's shares newest last, a
    `tenant_id-target_key-index` GSI answering "every share token on this target" without scanning
    the tenant, and a TTL on `expires_at`.

    A TTL, unlike `api-keys`. A share is a link a person hands out and forgets, so the table would
    otherwise grow without bound, and nobody is served by an expired share staying visible. Expiry
    is still checked on the read path, because the sweep is not prompt.
  EOT

  type = object({
    attributes = list(object({
      name = string
      type = string
    }))
    hash_key  = string
    range_key = optional(string)
    global_secondary_indexes = optional(list(object({
      name               = string
      hash_key           = string
      range_key          = optional(string)
      projection_type    = optional(string, "ALL")
      non_key_attributes = optional(list(string))
    })), [])
    ttl_attribute          = optional(string)
    point_in_time_recovery = optional(bool)
    deletion_protection    = optional(bool)
    tags                   = optional(map(string), {})
  })

  default = {
    attributes = [
      { name = "token_hash", type = "S" },
      { name = "tenant_id", type = "S" },
      { name = "created_at", type = "S" },
      { name = "target_key", type = "S" },
    ]
    hash_key = "token_hash"
    global_secondary_indexes = [
      {
        name      = "tenant_id-created_at-index"
        hash_key  = "tenant_id"
        range_key = "created_at"
      },
      {
        name      = "tenant_id-target_key-index"
        hash_key  = "tenant_id"
        range_key = "target_key"
      },
    ]
    ttl_attribute = "expires_at"
  }

  nullable = false

  validation {
    condition     = alltrue([for a in var.share_tokens_table.attributes : contains(["S", "N", "B"], a.type)])
    error_message = "Every attribute type must be S (string), N (number) or B (binary)."
  }

  validation {
    condition     = contains([for a in var.share_tokens_table.attributes : a.name], var.share_tokens_table.hash_key)
    error_message = "share_tokens_table.hash_key must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for g in var.share_tokens_table.global_secondary_indexes :
      contains([for a in var.share_tokens_table.attributes : a.name], g.hash_key)
      && (g.range_key == null || contains([for a in var.share_tokens_table.attributes : a.name], g.range_key))
    ])
    error_message = "Every share_tokens_table global secondary index hash_key and range_key must name one of that table's attributes."
  }
}

variable "share_tokens_table_key" {
  description = "Logical key the share-tokens table is created under, which is also its name suffix and its key in table_names. The package resolves \"share-tokens\" through webbpulse.dynamodb.table_name, so changing this only makes sense alongside a product that passes the table name explicitly."
  type        = string
  default     = "share-tokens"
  nullable    = false

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,255}$", var.share_tokens_table_key))
    error_message = "share_tokens_table_key may hold only letters, digits, underscores, hyphens and dots."
  }
}

variable "device_grant_enabled" {
  description = <<-EOT
    Create the two tables the OAuth 2.0 device authorization grant (RFC 8628) in
    `webbpulse.identity.device_grant_storage` reads and writes: `device-codes` and
    `device-grants`. Off by default, so an existing consumer's plan is empty until it turns the
    grant on.

    It is independent of `oauth_server_enabled`, `api_keys_table_enabled` and
    `share_tokens_table_enabled`. Turning it on creates the tables and extends the identity role's
    table grant. No `IDENTITY_*` variable follows it: the package also needs `device_clients` and
    `device_scopes_supported` before it boots with `device_grant_enabled` on, and this module
    knows neither, so the product sets the package flag itself and passes
    `dynamo_device_grant_stores` to the router.
  EOT

  type     = bool
  default  = false
  nullable = false
}

variable "device_grant_tables" {
  description = <<-EOT
    The device authorization grant tables, keyed by the logical name the package knows them by,
    in the same object shape as `tables`. Created only when `device_grant_enabled` is true.

    The default is `webbpulse.identity.device_grant_storage.DEVICE_GRANT_TABLES` written out:
    `device-codes` keyed by `device_code_hash` with a KEYS_ONLY `user_code_hash-index` GSI, and
    `device-grants` keyed by `grant_id` with a `user_id-index` GSI projecting every attribute.
    Both carry a TTL on `expires_at`. The key schemas are the package's contract: a hash key that
    does not match what the store writes fails at request time rather than at apply time.
  EOT

  type = map(object({
    attributes = list(object({
      name = string
      type = string
    }))
    hash_key  = string
    range_key = optional(string)
    global_secondary_indexes = optional(list(object({
      name               = string
      hash_key           = string
      range_key          = optional(string)
      projection_type    = optional(string, "ALL")
      non_key_attributes = optional(list(string))
    })), [])
    ttl_attribute          = optional(string)
    point_in_time_recovery = optional(bool)
    deletion_protection    = optional(bool)
    tags                   = optional(map(string), {})
  }))

  default = {
    "device-codes" = {
      attributes = [
        { name = "device_code_hash", type = "S" },
        { name = "user_code_hash", type = "S" },
      ]
      hash_key = "device_code_hash"
      global_secondary_indexes = [
        {
          name            = "user_code_hash-index"
          hash_key        = "user_code_hash"
          projection_type = "KEYS_ONLY"
        },
      ]
      ttl_attribute = "expires_at"
    }

    "device-grants" = {
      attributes = [
        { name = "grant_id", type = "S" },
        { name = "user_id", type = "S" },
      ]
      hash_key = "grant_id"
      global_secondary_indexes = [
        {
          name     = "user_id-index"
          hash_key = "user_id"
        },
      ]
      ttl_attribute = "expires_at"
    }
  }

  nullable = false

  validation {
    condition = alltrue([
      for t in var.device_grant_tables : alltrue([for a in t.attributes : contains(["S", "N", "B"], a.type)])
    ])
    error_message = "Every attribute type must be S (string), N (number) or B (binary)."
  }

  validation {
    condition = alltrue([
      for t in var.device_grant_tables : contains([for a in t.attributes : a.name], t.hash_key)
    ])
    error_message = "Each device_grant_tables hash_key must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.device_grant_tables : t.range_key == null || contains([for a in t.attributes : a.name], t.range_key)
    ])
    error_message = "A device_grant_tables range_key, when set, must name one of that table's attributes."
  }

  validation {
    condition = alltrue([
      for t in var.device_grant_tables : alltrue([
        for g in t.global_secondary_indexes : contains([for a in t.attributes : a.name], g.hash_key)
        && (g.range_key == null || contains([for a in t.attributes : a.name], g.range_key))
      ])
    ])
    error_message = "Every device_grant_tables global secondary index hash_key and range_key must name one of the same table's attributes. DynamoDB rejects an index key that has no attribute definition."
  }

  validation {
    condition = alltrue([
      for t in var.device_grant_tables : alltrue([
        for g in t.global_secondary_indexes : contains(["ALL", "KEYS_ONLY", "INCLUDE"], g.projection_type)
      ])
    ])
    error_message = "Every global secondary index projection_type must be ALL, KEYS_ONLY or INCLUDE."
  }

  validation {
    condition = alltrue([
      for k in keys(var.device_grant_tables) : can(regex("^[A-Za-z0-9_.-]{1,255}$", k))
    ])
    error_message = "Table keys may hold only letters, digits, underscores, hyphens and dots, which is what DynamoDB allows in a table name."
  }
}
