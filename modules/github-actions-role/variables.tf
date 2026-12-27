variable "role_name" {
  description = "Full name of the IAM role GitHub Actions assumes, for example carmodpicker-production-github-actions-deploy. It is the name as-is, not a prefix; a rename replaces the role."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", var.role_name))
    error_message = "role_name must be 1 to 64 characters of letters, digits and the characters + = , . @ _ -."
  }
}

variable "role_path" {
  description = "IAM path of the role. Changing it replaces the role, and the replacement is created before the old role is deleted; IAM role names are unique regardless of path, so change role_name in the same apply."
  type        = string
  default     = "/"

  validation {
    condition     = startswith(var.role_path, "/") && endswith(var.role_path, "/")
    error_message = "role_path must start and end with a slash, for example / or /deploy/."
  }
}

variable "role_description" {
  description = "Description shown on the IAM role. Leave null for none."
  type        = string
  default     = null
}

variable "max_session_duration" {
  description = "Maximum session duration in seconds for the role. GitHub's aws-actions/configure-aws-credentials asks for 3600 unless told otherwise."
  type        = number
  default     = 3600

  validation {
    condition     = var.max_session_duration >= 3600 && var.max_session_duration <= 43200
    error_message = "max_session_duration must be between 3600 and 43200 seconds."
  }
}

variable "permissions_boundary_arn" {
  description = "Optional ARN of a permissions boundary policy to set on the role."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags added to the role and, when created here, the OIDC provider, on top of the provider's default_tags. Leave empty to rely on default_tags alone, which is what an estate that never set resource tags explicitly does today."
  type        = map(string)
  default     = {}
}

variable "subjects" {
  description = "GitHub OIDC subject claims allowed to assume the role, matched with StringLike, in addition to any repository renders. Each is a full repo:ORG/REPO:<claim> string: repo:WebbPulse/CarModPicker:environment:production admits only jobs bound to that environment, repo:WebbPulse/CarModPicker:ref:refs/heads/main only pushes to main, repo:WebbPulse/CarModPicker:pull_request only pull request runs. GitHub also issues the rename-proof form repo:ORG@ORG_ID/REPO@REPO_ID:<claim>, which repository renders for you. The wildcards * and ? are rejected unless allow_wildcard_subjects is true, because repo:ORG/REPO:* admits every workflow on every branch, including a pull request branch anyone with write access can push. Together with repository it must yield at least one subject."
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.subjects) > 0 || var.repository != null
    error_message = "Set subjects, repository, or both; with neither the role trusts no subject and nobody can assume it."
  }

  validation {
    condition     = alltrue([for s in var.subjects : startswith(s, "repo:") && length(split(":", s)) >= 3])
    error_message = "Every subject must look like repo:ORG/REPO:<claim>, for example repo:WebbPulse/CarModPicker:environment:production."
  }

  validation {
    condition     = var.allow_wildcard_subjects || alltrue([for s in var.subjects : !strcontains(s, "*") && !strcontains(s, "?")])
    error_message = "subjects must not contain the StringLike wildcards * or ?. Name the exact claims instead, for example repo:ORG/REPO:environment:production, or set allow_wildcard_subjects = true to accept a wildcard deliberately."
  }

  validation {
    condition     = length(distinct(var.subjects)) == length(var.subjects)
    error_message = "subjects contains a duplicate entry."
  }
}

variable "repository" {
  description = <<-EOT
    The GitHub repository whose workflows may assume the role, rendered into rename-proof OIDC
    subjects of the form repo:OWNER@OWNER_ID/NAME@ID:<claim>. That form is what a repository with
    immutable subject claims issues, and it stays pinned to the numeric ids, so a freed and
    re-registered owner or repository name cannot pass it. The plain repo:OWNER/NAME form is
    never rendered; list it in subjects only for a repository that still issues it.
      owner         organization or user login, for example WebbPulse
      owner_id      numeric id of that owner
      name          repository name
      id            numeric id of the repository
      environments  GitHub Environment names, each rendered as :environment:<name>
      branches      branch names, each rendered as :ref:refs/heads/<branch>
      pull_request  true renders :pull_request, admitting pull request runs
    At least one environment, branch or pull_request is required. The rendered subjects are
    merged with subjects, duplicates dropped. null renders nothing.
  EOT
  type = object({
    owner        = string
    owner_id     = number
    name         = string
    id           = number
    environments = optional(list(string), [])
    branches     = optional(list(string), [])
    pull_request = optional(bool, false)
  })
  default = null

  validation {
    condition     = var.repository == null || can(regex("^[A-Za-z0-9][A-Za-z0-9-]*$", var.repository.owner))
    error_message = "repository.owner must be a GitHub login: letters, digits and hyphens, for example WebbPulse."
  }

  validation {
    condition     = var.repository == null || can(regex("^[A-Za-z0-9._-]+$", var.repository.name))
    error_message = "repository.name must be a GitHub repository name: letters, digits, dots, hyphens and underscores."
  }

  validation {
    condition     = var.repository == null || (try(var.repository.owner_id > 0 && floor(var.repository.owner_id) == var.repository.owner_id && var.repository.id > 0 && floor(var.repository.id) == var.repository.id, false))
    error_message = "repository.owner_id and repository.id must be the positive whole-number ids GitHub assigns, as the API returns them in owner.id and id."
  }

  validation {
    condition     = var.repository == null || length(var.repository.environments) + length(var.repository.branches) > 0 || var.repository.pull_request
    error_message = "repository must name at least one environment or branch, or set pull_request; a repository with no claim renders no subject."
  }

  validation {
    condition     = var.repository == null || alltrue([for v in concat(var.repository.environments, var.repository.branches) : length(v) > 0 && !strcontains(v, "*") && !strcontains(v, "?") && !strcontains(v, ":")])
    error_message = "repository.environments and repository.branches must be non-empty names without *, ? or :, so every rendered subject is an exact claim."
  }
}

variable "allow_wildcard_subjects" {
  description = "Accept * and ? in subjects. Off by default so a role cannot trust every workflow, branch and pull request of a repository by accident; set it to true only for a role that must, and prefer environment-bound subjects."
  type        = bool
  default     = false
}

variable "audience" {
  description = "Audience (aud) claim the trust policy requires and, when the OIDC provider is created here, its client id. aws-actions/configure-aws-credentials requests sts.amazonaws.com."
  type        = string
  default     = "sts.amazonaws.com"

  validation {
    condition     = length(var.audience) > 0
    error_message = "audience must not be empty."
  }
}

variable "create_oidc_provider" {
  description = "Create the account-level IAM OIDC provider for token.actions.githubusercontent.com. An account has at most one provider per URL, so set this to false in the second stack that needs it within the same account and pass oidc_provider_arn instead."
  type        = bool
  default     = true
}

variable "oidc_provider_arn" {
  description = "ARN of an existing token.actions.githubusercontent.com OIDC provider, used as the trust policy principal when create_oidc_provider is false. Ignored when the provider is created here."
  type        = string
  default     = null

  validation {
    condition     = var.create_oidc_provider || var.oidc_provider_arn != null
    error_message = "oidc_provider_arn must be set when create_oidc_provider is false."
  }

  validation {
    condition     = var.oidc_provider_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:oidc-provider/token\\.actions\\.githubusercontent\\.com$", var.oidc_provider_arn))
    error_message = "oidc_provider_arn must look like arn:aws:iam::<account>:oidc-provider/token.actions.githubusercontent.com."
  }
}

variable "oidc_thumbprints" {
  description = "Server certificate thumbprints on the created OIDC provider. AWS verifies GitHub's tokens against its own trusted CA store since 2023, so these are informational, but the resource still requires the list and changing it updates the provider in place. The default is the pair both estates were created with."
  type        = list(string)
  default = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]

  validation {
    condition     = length(var.oidc_thumbprints) >= 1 && length(var.oidc_thumbprints) <= 5 && alltrue([for t in var.oidc_thumbprints : can(regex("^[0-9a-f]{40}$", t))])
    error_message = "oidc_thumbprints must hold 1 to 5 lowercase 40-character hexadecimal SHA-1 thumbprints."
  }
}

variable "inline_policy_name" {
  description = "Name of the single inline policy that carries policy_statements."
  type        = string
  default     = "deploy-permissions"

  validation {
    condition     = can(regex("^[A-Za-z0-9+=,.@_-]{1,128}$", var.inline_policy_name))
    error_message = "inline_policy_name must be 1 to 128 characters of letters, digits and the characters + = , . @ _ -."
  }
}

variable "policy_statements" {
  description = "Statements of the inline deploy policy, one object per IAM statement. Give either actions or not_actions, and either resources or not_resources; effect defaults to Allow, sid and condition are optional. condition is operator -> key -> values, for example { StringEquals = { \"aws:ResourceTag/Project\" = [\"x\"] } }. Every one-or-many field renders as a bare JSON string when it holds exactly one element and as a list otherwise, which is how hand-written policies are usually written. An empty list creates no inline policy, for roles whose permissions are attached from outside using role_name."
  type = list(object({
    sid           = optional(string)
    effect        = optional(string, "Allow")
    actions       = optional(list(string))
    not_actions   = optional(list(string))
    resources     = optional(list(string))
    not_resources = optional(list(string))
    condition     = optional(map(map(list(string))))
  }))
  default = []

  validation {
    condition     = alltrue([for s in var.policy_statements : contains(["Allow", "Deny"], s.effect)])
    error_message = "Every statement's effect must be Allow or Deny."
  }

  validation {
    condition     = alltrue([for s in var.policy_statements : length(coalesce(s.actions, [])) > 0 != (length(coalesce(s.not_actions, [])) > 0)])
    error_message = "Every statement needs exactly one of actions or not_actions, with at least one entry. IAM rejects a statement that carries both Action and NotAction."
  }

  validation {
    condition     = alltrue([for s in var.policy_statements : length(coalesce(s.resources, [])) > 0 != (length(coalesce(s.not_resources, [])) > 0)])
    error_message = "Every statement needs exactly one of resources or not_resources, with at least one entry. Use \"*\" as the resource for actions that do not support resource-level permissions."
  }

  validation {
    condition     = alltrue([for s in var.policy_statements : s.condition == null || alltrue([for op, kv in coalesce(s.condition, {}) : length(kv) > 0 && alltrue([for k, v in kv : length(v) > 0])])])
    error_message = "Every condition operator needs at least one key, and every key at least one value."
  }

  validation {
    condition     = length(distinct(compact([for s in var.policy_statements : s.sid == null ? "" : s.sid]))) == length(compact([for s in var.policy_statements : s.sid == null ? "" : s.sid]))
    error_message = "Statement sids must be unique within the policy. Statements without a sid are ignored by this check; IAM only requires sids to be unique among the statements that have one."
  }
}

variable "lambda_image_deploy" {
  description = "Preset for deploying container image Lambda functions. function_arns get lambda:UpdateFunctionCode, PublishVersion, GetFunction, GetFunctionConfiguration and GetFunctionCodeSigningConfig (sid LambdaImageDeploy). invoke_function_arns get lambda:InvokeFunction for a post deploy smoke invoke (sid LambdaSmokeInvoke); null reuses function_arns and an empty list grants no invoke. Each ARN names one function, or ends in a single * after a non-empty name prefix, such as arn:aws:lambda:<region>:<account>:function:<product>-<env>-*, to cover every function with that prefix, including ones added later; a bare function:* is rejected. The statements go in a managed policy named <role_name>-lambda-image-deploy attached to the role, not in the inline policy. Null, the default, adds nothing."
  type = object({
    function_arns        = list(string)
    invoke_function_arns = optional(list(string))
  })
  default = null

  validation {
    condition     = var.lambda_image_deploy == null || length(try(var.lambda_image_deploy.function_arns, [])) > 0
    error_message = "lambda_image_deploy needs at least one function_arns entry."
  }

  validation {
    condition = var.lambda_image_deploy == null || alltrue([
      for arn in concat(try(var.lambda_image_deploy.function_arns, []), try(var.lambda_image_deploy.invoke_function_arns, null) == null ? [] : var.lambda_image_deploy.invoke_function_arns) :
      can(regex("^arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9_-]+\\*?$", arn))
    ])
    error_message = "Every lambda_image_deploy ARN must be an unqualified Lambda function ARN of the form arn:aws:lambda:<region>:<account>:function:<name>, or a function name prefix with one trailing *, such as function:<product>-<env>-*. A bare function:* and a * anywhere else are rejected."
  }
}

variable "lambda_zip_deploy" {
  description = "Preset for deploying zip Lambda functions that sit behind an alias, such as the lambda-api module's API and worker functions. function_arns get lambda:GetFunction, GetFunctionConfiguration, UpdateFunctionCode, PublishVersion, GetAlias and UpdateAlias on each function and on <arn>:*, which covers its versions and aliases (sid LambdaZipDeploy). invoke_function_arns get lambda:InvokeFunction on each function and on <arn>:*, so a post deploy smoke invoke of an alias is allowed (sid LambdaSmokeInvoke). Unlike lambda_image_deploy, omitting it or passing an empty list grants no invoke, so callers that predate the input plan no change; pass the same ARNs as function_arns to smoke the deployed functions. Pass unqualified ARNs; from lambda-api write concat([module.lambda_api.function_arn], [for w in values(module.lambda_api.workers) : w.function_arn]), or build them from the function names as arn:aws:lambda:<region>:<account>:function:<name> so the policy does not wait on the functions. An ARN may instead end in a single * after a non-empty function name prefix, such as function:<product>-<env>-*, to cover every function with that prefix; the * already matches the qualifiers, so such an ARN is granted as is, without an extra <arn>:*. A bare function:* is rejected. The statement goes in a managed policy named <role_name>-lambda-zip-deploy attached to the role, not in the inline policy. Null, the default, adds nothing."
  type = object({
    function_arns        = list(string)
    invoke_function_arns = optional(list(string), [])
  })
  default = null

  validation {
    condition     = var.lambda_zip_deploy == null || length(try(var.lambda_zip_deploy.function_arns, [])) > 0
    error_message = "lambda_zip_deploy needs at least one function_arns entry."
  }

  validation {
    condition = var.lambda_zip_deploy == null || alltrue([
      for arn in concat(try(var.lambda_zip_deploy.function_arns, []), try(var.lambda_zip_deploy.invoke_function_arns, [])) :
      can(regex("^arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9_-]+\\*?$", arn))
    ])
    error_message = "Every lambda_zip_deploy ARN must be an unqualified Lambda function ARN of the form arn:aws:lambda:<region>:<account>:function:<name>, or a function name prefix with one trailing *, such as function:<product>-<env>-*; the preset adds the :* qualifier itself. A bare function:* and a * anywhere else are rejected."
  }

  validation {
    condition     = var.lambda_zip_deploy == null || length(distinct(try(var.lambda_zip_deploy.function_arns, []))) == length(try(var.lambda_zip_deploy.function_arns, []))
    error_message = "lambda_zip_deploy.function_arns contains a duplicate entry."
  }

  validation {
    condition     = var.lambda_zip_deploy == null || length(distinct(try(var.lambda_zip_deploy.invoke_function_arns, []))) == length(try(var.lambda_zip_deploy.invoke_function_arns, []))
    error_message = "lambda_zip_deploy.invoke_function_arns contains a duplicate entry."
  }
}

variable "lambda_invoke_aliases" {
  description = "Aliases the role may invoke, such as the alias a post deploy smoke invoke calls, one { function_arn, alias } per grant. Each entry grants lambda:InvokeFunction on exactly <function_arn>:<alias> (sid LambdaAliasInvoke), never <function_arn>:* or the unqualified function, so the role cannot invoke $LATEST, another version or another alias. function_arn is an unqualified Lambda function ARN of the form arn:aws:lambda:<region>:<account>:function:<name>, with no wildcard and no qualifier; from lambda-api pass module.lambda_api.function_arn and module.lambda_api.alias_name. alias is a Lambda alias name: 1 to 128 letters, digits, - or _, not all digits, since that names a version. Entries must be distinct. The statement goes in a managed policy named <role_name>-lambda-invoke-aliases attached to the role, not in the inline policy. An empty list, the default, adds nothing."
  type = list(object({
    function_arn = string
    alias        = string
  }))
  default  = []
  nullable = false

  validation {
    condition = alltrue([
      for a in var.lambda_invoke_aliases :
      can(regex("^arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9_-]+$", a.function_arn))
    ])
    error_message = "Every lambda_invoke_aliases function_arn must be an unqualified Lambda function ARN of the form arn:aws:lambda:<region>:<account>:function:<name>. A wildcard, a :<qualifier> suffix and any other ARN are rejected; the module appends the alias itself."
  }

  validation {
    condition = alltrue([
      for a in var.lambda_invoke_aliases :
      can(regex("^[A-Za-z0-9_-]{1,128}$", a.alias)) && !can(regex("^[0-9]+$", a.alias))
    ])
    error_message = "Every lambda_invoke_aliases alias must be a Lambda alias name: 1 to 128 letters, digits, - or _, and not all digits. A wildcard, $LATEST and a version number are rejected."
  }

  validation {
    condition     = length(distinct([for a in var.lambda_invoke_aliases : "${a.function_arn}:${a.alias}"])) == length(var.lambda_invoke_aliases)
    error_message = "lambda_invoke_aliases contains a duplicate entry."
  }
}

variable "ecr_push" {
  description = "Preset for pushing images to ECR. Adds ecr:GetAuthorizationToken on * (sid EcrAuth), the layer upload, PutImage and read actions on repository_arns (sid EcrPush), and the four pull actions on pull_repository_arns, for example a shared base image in another account (sid EcrPull). The statements go in a managed policy named <role_name>-ecr-push attached to the role, not in the inline policy. ecr:SetRepositoryPolicy is deliberately left out; grant it through policy_statements if a workflow really sets a repository policy. Null, the default, adds nothing."
  type = object({
    repository_arns      = list(string)
    pull_repository_arns = optional(list(string), [])
  })
  default = null

  validation {
    condition     = var.ecr_push == null || length(try(var.ecr_push.repository_arns, [])) > 0
    error_message = "ecr_push needs at least one repository_arns entry."
  }

  validation {
    condition = var.ecr_push == null || alltrue([
      for arn in concat(try(var.ecr_push.repository_arns, []), try(var.ecr_push.pull_repository_arns, [])) :
      can(regex("^arn:aws[a-z-]*:ecr:[a-z0-9-]+:[0-9]{12}:repository/.+$", arn))
    ])
    error_message = "Every ecr_push ARN must be an ECR repository ARN of the form arn:aws:ecr:<region>:<account>:repository/<name>. A repository URL is not an ARN."
  }
}

variable "spa_deploy" {
  description = "Preset for syncing a single page app to S3 and invalidating its CloudFront cache. bucket_arns get s3:PutObject, GetObject, DeleteObject and ListBucket on the bucket and every object in it (sid SpaSync); distribution_arns get cloudfront:CreateInvalidation and GetInvalidation (sid SpaInvalidate), and an empty list grants no invalidation. The statements go in a managed policy named <role_name>-spa-deploy attached to the role, not in the inline policy. Null, the default, adds nothing."
  type = object({
    bucket_arns       = list(string)
    distribution_arns = optional(list(string), [])
  })
  default = null

  validation {
    condition     = var.spa_deploy == null || length(try(var.spa_deploy.bucket_arns, [])) > 0
    error_message = "spa_deploy needs at least one bucket_arns entry."
  }

  validation {
    condition = var.spa_deploy == null || alltrue([
      for arn in try(var.spa_deploy.bucket_arns, []) : can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9.-]+$", arn))
    ])
    error_message = "Every spa_deploy bucket_arns entry must be a bucket ARN of the form arn:aws:s3:::<bucket>, without a /* suffix; the preset adds the object ARN itself."
  }

  validation {
    condition = var.spa_deploy == null || alltrue([
      for arn in try(var.spa_deploy.distribution_arns, []) : can(regex("^arn:aws[a-z-]*:cloudfront::[0-9]{12}:distribution/[A-Z0-9]+$", arn))
    ])
    error_message = "Every spa_deploy distribution_arns entry must be a CloudFront distribution ARN of the form arn:aws:cloudfront::<account>:distribution/<id>."
  }
}

variable "codeartifact_read" {
  description = "Preset for reading packages from the shared CodeArtifact domain, for CI and deploy jobs that run pip, uv or npm against it. Adds codeartifact:GetAuthorizationToken on the domain (sid CodeArtifactToken), the ten package read actions of the codeartifact module's reader_repository_actions on each repository and its package/<domain>/<repository>/* ARN (sid CodeArtifactRead), and sts:GetServiceBearerToken on * for the codeartifact.amazonaws.com service only (sid CodeArtifactBearerToken). domain_owner, domain and repositories default to the WebbPulse-Artifacts domain; region null means the provider's region. The statements go in a managed policy named <role_name>-codeartifact-read attached to the role, not in the inline policy. Null, the default, adds nothing; {} grants the shared domain."
  type = object({
    domain_owner = optional(string, "432410731887")
    domain       = optional(string, "webbpulse")
    region       = optional(string)
    repositories = optional(list(string), ["npm", "npm-store", "pypi-store", "python", "shared"])
  })
  default = null

  validation {
    condition     = var.codeartifact_read == null || can(regex("^[0-9]{12}$", try(var.codeartifact_read.domain_owner, "")))
    error_message = "codeartifact_read.domain_owner must be a 12 digit AWS account ID."
  }

  validation {
    condition     = var.codeartifact_read == null || can(regex("^[a-z][a-z0-9-]{0,48}[a-z0-9]$", try(var.codeartifact_read.domain, "")))
    error_message = "codeartifact_read.domain must be 2 to 50 characters, start with a lowercase letter, end with a lowercase letter or digit, and hold only lowercase letters, digits and hyphens."
  }

  validation {
    condition     = var.codeartifact_read == null || try(var.codeartifact_read.region, null) == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", try(var.codeartifact_read.region, "")))
    error_message = "codeartifact_read.region must be an AWS region such as us-west-2, or null for the provider's region."
  }

  validation {
    condition     = var.codeartifact_read == null || length(try(var.codeartifact_read.repositories, [])) > 0
    error_message = "codeartifact_read.repositories needs at least one repository."
  }

  validation {
    condition = var.codeartifact_read == null || alltrue([
      for r in try(var.codeartifact_read.repositories, []) : can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{1,99}$", r))
    ])
    error_message = "Every codeartifact_read.repositories entry must be a repository name of 2 to 100 letters, digits and . _ - starting with a letter or digit, not an ARN."
  }

  validation {
    condition     = var.codeartifact_read == null || length(distinct(try(var.codeartifact_read.repositories, []))) == length(try(var.codeartifact_read.repositories, []))
    error_message = "codeartifact_read.repositories contains a duplicate entry."
  }
}

variable "lambda_artifact_upload" {
  description = "Preset for uploading Lambda zips to the account's artifact bucket, the webbpulse-lambda-artifacts-<account>-<region> bucket WebbPulse-Platform creates and python-lambda-zip.yml uploads to. Adds s3:ListBucket on the bucket (sid LambdaArtifactList) and s3:GetObject, GetObjectVersion and PutObject on <bucket>/<prefix>* (sid LambdaArtifactReadWrite). prefix defaults to lambda/ and must end in /; account_id and region null mean the caller's account and the provider's region. The bucket name is resolved here, once, and returned as the lambda_artifact_bucket_name output. The statements go in a managed policy named <role_name>-lambda-artifact-upload attached to the role, not in the inline policy. Null, the default, adds nothing; {} grants uploads under lambda/."
  type = object({
    prefix     = optional(string, "lambda/")
    account_id = optional(string)
    region     = optional(string)
  })
  default = null

  validation {
    condition     = var.lambda_artifact_upload == null || can(regex("^[A-Za-z0-9!_.()'-]+(/[A-Za-z0-9!_.()'-]+)*/$", try(var.lambda_artifact_upload.prefix, "")))
    error_message = "lambda_artifact_upload.prefix must be a key prefix such as lambda/ or lambda/api/: no leading slash, no wildcard, no empty segment, and a trailing slash."
  }

  validation {
    condition     = var.lambda_artifact_upload == null || try(var.lambda_artifact_upload.account_id, null) == null || can(regex("^[0-9]{12}$", try(var.lambda_artifact_upload.account_id, "")))
    error_message = "lambda_artifact_upload.account_id must be a 12 digit AWS account ID, or null for the caller's account."
  }

  validation {
    condition     = var.lambda_artifact_upload == null || try(var.lambda_artifact_upload.region, null) == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", try(var.lambda_artifact_upload.region, "")))
    error_message = "lambda_artifact_upload.region must be an AWS region such as us-west-2, or null for the provider's region."
  }
}

variable "managed_statements" {
  description = "Statements for a customer-managed policy named <role_name>-managed-statements, attached to the role, in the same shape as policy_statements. Use it for statements that would push the inline policy past IAM's 10240-character inline limit; the managed policy has its own 6144-character limit. An empty list, the default, creates no such policy."
  type = list(object({
    sid           = optional(string)
    effect        = optional(string, "Allow")
    actions       = optional(list(string))
    not_actions   = optional(list(string))
    resources     = optional(list(string))
    not_resources = optional(list(string))
    condition     = optional(map(map(list(string))))
  }))
  default = []

  validation {
    condition     = alltrue([for s in var.managed_statements : contains(["Allow", "Deny"], s.effect)])
    error_message = "Every managed_statements effect must be Allow or Deny."
  }

  validation {
    condition     = alltrue([for s in var.managed_statements : length(coalesce(s.actions, [])) > 0 != (length(coalesce(s.not_actions, [])) > 0)])
    error_message = "Every managed_statements entry needs exactly one of actions or not_actions, with at least one entry."
  }

  validation {
    condition     = alltrue([for s in var.managed_statements : length(coalesce(s.resources, [])) > 0 != (length(coalesce(s.not_resources, [])) > 0)])
    error_message = "Every managed_statements entry needs exactly one of resources or not_resources, with at least one entry."
  }

  validation {
    condition     = alltrue([for s in var.managed_statements : s.condition == null || alltrue([for op, kv in coalesce(s.condition, {}) : length(kv) > 0 && alltrue([for k, v in kv : length(v) > 0])])])
    error_message = "Every managed_statements condition operator needs at least one key, and every key at least one value."
  }

  validation {
    condition     = length(distinct(compact([for s in var.managed_statements : s.sid == null ? "" : s.sid]))) == length(compact([for s in var.managed_statements : s.sid == null ? "" : s.sid]))
    error_message = "managed_statements sids must be unique within the policy."
  }
}

variable "additional_policy_arns" {
  description = "ARNs of managed policies the consumer owns, AWS managed or customer managed, to attach to the role. Attachments are indexed by position, so reordering the list replaces attachments; append new ARNs at the end."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for arn in var.additional_policy_arns : can(regex("^arn:aws[a-z-]*:iam::(aws|[0-9]{12}):policy/.+$", arn))])
    error_message = "Every additional_policy_arns entry must be an IAM policy ARN of the form arn:aws:iam::<account>:policy/<name> or arn:aws:iam::aws:policy/<name>."
  }

  validation {
    condition     = length(distinct(var.additional_policy_arns)) == length(var.additional_policy_arns)
    error_message = "additional_policy_arns must not repeat an ARN."
  }
}
