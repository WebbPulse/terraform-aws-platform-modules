# terraform-aws-github-actions-role

The IAM role a repository's GitHub Actions workflows assume to deploy, trusted through GitHub's
OIDC provider so no long-lived AWS keys live in GitHub. One inline policy carries the hand written
deploy statements, each enabled preset gets its own attached managed policy, and the module can
create the account-level OIDC provider or trust one that exists.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/github-actions-role`.

## Usage

```hcl
module "github_actions_role" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/github-actions-role"
  version = "~> 2.38"

  role_name = "${local.prefix}-github-actions-deploy"
  subjects  = ["repo:WebbPulse/ExampleRepo:environment:production"]

  policy_statements = [
    {
      actions   = ["s3:PutObject", "s3:GetObject"]
      resources = ["${aws_s3_bucket.artifacts.arn}/*"]
    },
  ]
}
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `role_name` | Full role name, taken as-is; a rename replaces the role | required |
| `role_path` | IAM path of the role; changing it replaces the role, so change `role_name` with it | `"/"` |
| `role_description` | Description shown on the IAM role | `null` |
| `max_session_duration` | Maximum session duration in seconds, 3600 to 43200 | `3600` |
| `permissions_boundary_arn` | ARN of a permissions boundary policy to set on the role | `null` |
| `tags` | Tags on the role and, when created here, the OIDC provider | `{}` |
| `subjects` | GitHub OIDC `sub` claims allowed to assume the role, matched with `StringLike`; `*` and `?` rejected unless `allow_wildcard_subjects`. Set this, `repository`, or both | `[]` |
| `repository` | `{ owner, owner_id, name, id, environments, branches, pull_request }`, rendered into rename-proof `repo:OWNER@OWNER_ID/NAME@ID:<claim>` subjects and merged after `subjects` | `null` |
| `allow_wildcard_subjects` | Accept `*` and `?` in `subjects` | `false` |
| `audience` | Required `aud` claim and the created provider's client id | `"sts.amazonaws.com"` |
| `create_oidc_provider` | Create the account's `token.actions.githubusercontent.com` provider | `true` |
| `oidc_provider_arn` | Existing provider ARN, required when `create_oidc_provider` is false | `null` |
| `oidc_thumbprints` | Thumbprints on the created provider; informational since 2023 | the two GitHub thumbprints |
| `inline_policy_name` | Name of the single inline policy carrying `policy_statements` | `"deploy-permissions"` |
| `policy_statements` | Statements of the inline deploy policy; empty creates no inline policy | `[]` |
| `managed_statements` | Statements in the same shape for an attached `<role_name>-managed-statements` policy; empty creates none | `[]` |
| `additional_policy_arns` | Consumer-owned or AWS managed policy ARNs to attach, by position | `[]` |
| `lambda_image_deploy` | Preset: `{ function_arns, invoke_function_arns }` for image deploys and a smoke invoke | `null` |
| `lambda_zip_deploy` | Preset: `{ function_arns, invoke_function_arns }` for zip deploys that publish a version and move an alias, and an alias smoke invoke | `null` |
| `lambda_invoke_aliases` | Preset: `[{ function_arn, alias }]`, `lambda:InvokeFunction` on exactly each `<function_arn>:<alias>`, never `<arn>:*` | `[]` |
| `ecr_push` | Preset: `{ repository_arns, pull_repository_arns }` for ECR auth, push and base image pull | `null` |
| `spa_deploy` | Preset: `{ bucket_arns, distribution_arns }` for an S3 sync and CloudFront invalidation | `null` |
| `codeartifact_read` | Preset: `{ domain_owner, domain, region, repositories }` for package reads from CodeArtifact; `{}` means the shared `webbpulse` domain | `null` |
| `lambda_artifact_upload` | Preset: `{ prefix, account_id, region }` for zip uploads to the account's Lambda artifact bucket; `{}` means `lambda/` in the caller's account and region | `null` |

Each `policy_statements` entry is an object:

```hcl
{
  sid           = optional(string)
  effect        = optional(string, "Allow")
  actions       = optional(list(string))
  not_actions   = optional(list(string))
  resources     = optional(list(string))
  not_resources = optional(list(string))
  condition     = optional(map(map(list(string))))  # operator -> key -> values
}
```

Each enabled preset renders its fixed statements into its own customer-managed policy, named
`<role_name>-<preset>` with hyphens (`<role_name>-lambda-zip-deploy`), attached to the role:

| Preset | Sid | Grants |
| --- | --- | --- |
| `lambda_image_deploy` | `LambdaImageDeploy` | `lambda:UpdateFunctionCode`, `PublishVersion`, `GetFunction`, `GetFunctionConfiguration`, `GetFunctionCodeSigningConfig` on `function_arns` |
| `lambda_image_deploy` | `LambdaSmokeInvoke` | `lambda:InvokeFunction` on `invoke_function_arns`; null reuses `function_arns`, `[]` drops the statement |
| `lambda_zip_deploy` | `LambdaZipDeploy` | `lambda:GetFunction`, `GetFunctionConfiguration`, `UpdateFunctionCode`, `PublishVersion`, `GetAlias`, `UpdateAlias` on each of `function_arns` and `<arn>:*` |
| `lambda_zip_deploy` | `LambdaSmokeInvoke` | `lambda:InvokeFunction` on each of `invoke_function_arns` and `<arn>:*`; omitted or `[]` drops the statement |
| `lambda_invoke_aliases` | `LambdaAliasInvoke` | `lambda:InvokeFunction` on each `<function_arn>:<alias>` and nothing else; `[]` creates no policy |
| `ecr_push` | `EcrAuth` | `ecr:GetAuthorizationToken` on `*` |
| `ecr_push` | `EcrPush` | layer upload, `PutImage`, `BatchGetImage`, `DescribeImages`, `GetDownloadUrlForLayer`, `GetRepositoryPolicy` on `repository_arns` |
| `ecr_push` | `EcrPull` | `BatchCheckLayerAvailability`, `BatchGetImage`, `DescribeImages`, `GetDownloadUrlForLayer` on `pull_repository_arns`, omitted when empty |
| `spa_deploy` | `SpaSync` | `s3:PutObject`, `GetObject`, `DeleteObject`, `ListBucket` on each bucket and `<bucket>/*` |
| `spa_deploy` | `SpaInvalidate` | `cloudfront:CreateInvalidation`, `GetInvalidation` on `distribution_arns`, omitted when empty |
| `codeartifact_read` | `CodeArtifactToken` | `codeartifact:GetAuthorizationToken` on the domain |
| `codeartifact_read` | `CodeArtifactRead` | the `codeartifact` module's ten default reader actions on each repository and `package/<domain>/<repository>/*` |
| `codeartifact_read` | `CodeArtifactBearerToken` | `sts:GetServiceBearerToken` on `*`, only for `sts:AWSServiceName` `codeartifact.amazonaws.com` |
| `lambda_artifact_upload` | `LambdaArtifactList` | `s3:ListBucket` on `webbpulse-lambda-artifacts-<account>-<region>` |
| `lambda_artifact_upload` | `LambdaArtifactReadWrite` | `s3:GetObject`, `GetObjectVersion`, `PutObject` on `<bucket>/<prefix>*` |

## Outputs

| Name | Description |
| --- | --- |
| `role_arn` | Role ARN; set it as `AWS_DEPLOY_ROLE_ARN` on the GitHub environment |
| `role_name` | Role name, for attachments made outside the module |
| `oidc_provider_arn` | ARN of the provider the role trusts, created or passed in |
| `managed_policy_arns` | ARNs of the managed policies the module created, keyed by preset or `managed_statements` |
| `preset_policy_attachment_ids` | IDs of the role attachments of those policies, same keys, for `depends_on` |
| `lambda_artifact_bucket_name` | The artifact bucket `lambda_artifact_upload` resolved, or null; pass it to `lambda-api` instead of rebuilding the name |
| `subjects` | Every `sub` claim the trust policy admits: `subjects`, then what `repository` rendered |

## Gotchas

- Newer repositories get immutable OIDC subjects of the form
  `repo:WebbPulse@<org-id>/<repo>@<repo-id>`. Pass `repository` with the owner and repository ids
  and the module renders that form for each environment, branch and `pull_request` claim. It never
  renders the plain `repo:OWNER/NAME` form: a freed owner name can be re-registered, and whoever
  takes it would pass a plain-form trust. A repository that still issues the plain form lists it in
  `subjects`.
- Since 2.38.0 `subjects` rejects `*` and `?`. `repo:ORG/REPO:*` trusts every workflow on every
  branch and pull request, so a deploy role should name `environment:<env>` or
  `ref:refs/heads/<branch>` claims. A role that already trusts a wildcard keeps its trust policy
  unchanged by setting `allow_wildcard_subjects = true`.
- An AWS account holds at most one OIDC provider per URL. The second stack in the same account
  must set `create_oidc_provider = false` and pass `oidc_provider_arn`, or the apply fails with
  EntityAlreadyExists.
- Every statement needs exactly one of `actions` or `not_actions` and exactly one of `resources`
  or `not_resources`; IAM rejects a statement carrying both forms. Use `"*"` for actions with no
  resource-level permissions.
- One-or-many fields render as a bare JSON string when they hold exactly one element and as a list
  otherwise, matching hand-written policy documents.
- The presets only add permission statements. They never touch `subjects`, the trust policy, or
  the wildcard check, so a role keeps the immutable `repo:WebbPulse@<org-id>/<repo>@<repo-id>` subject
  it already trusts.
- **Adopting a preset rewrites the policy text, not the role.** The preset sids replace the hand
  written ones (`EcrPushDomainImages` becomes `EcrPush`, `SharedBaseImagePull` becomes `EcrPull`), so
  the adoption plan adds the preset's managed policy and attachment and shrinks `deploy-permissions`.
  Since 2.52.0 a preset lives in its own policy document, so a `policy_statements` sid that matches
  a preset sid is accepted.
- **Upgrading to 2.52.0 moves preset statements; it does not change permissions.** The plan adds
  one `aws_iam_policy` and attachment per enabled preset and updates `deploy-permissions` in place
  to drop the preset statements, or destroys it when `policy_statements` is empty. The inline
  policy depends on the attachments, so the managed grant is attached before the inline one goes.
- `ecr_push` deliberately leaves out `ecr:SetRepositoryPolicy`: a deploy role that can rewrite the
  repository policy can grant itself, or anyone, pull and push. Keep it in `policy_statements` only
  if a workflow really sets the policy.
- `lambda_image_deploy` takes unqualified function ARNs. A `lambda:InvokeFunction` grant on the
  unqualified ARN covers `$LATEST` only, which is what a post deploy smoke invoke calls.
- `lambda_zip_deploy` also takes unqualified function ARNs and adds `<arn>:*` itself, so the
  deploy job can publish versions and move any alias. With `lambda-api`, pass
  `concat([module.lambda_api.function_arn], [for w in values(module.lambda_api.workers) : w.function_arn])`,
  or build the ARNs from the function names so the policy does not wait on the functions. It
  grants the same Lambda actions as `lambda-api`'s `deploy_policy_json` but not its artifact
  `s3:GetObject`; grant that through `policy_statements`.
- `lambda_zip_deploy.invoke_function_arns` differs from `lambda_image_deploy`'s: omitted means no
  invoke, not the deployed functions, so a caller that predates it plans no change. The smoke
  invoke calls an alias, so the grant covers `<arn>:*`. Pass the same list as `function_arns` to
  smoke every deployed function.
- `lambda_invoke_aliases` is the narrow smoke invoke: each `{ function_arn, alias }` grants
  `lambda:InvokeFunction` on `<function_arn>:<alias>` only, so the role cannot invoke `$LATEST`,
  another version or another alias. With `lambda-api`, pass `module.lambda_api.function_arn` and
  `module.lambda_api.alias_name`. It takes no wildcard, no qualified ARN, no `$LATEST` and no
  version number; use it instead of `lambda_zip_deploy.invoke_function_arns` when the smoke only
  calls the alias it just moved.
- Both Lambda presets accept a function name prefix ending in one `*`, such as
  `arn:aws:lambda:<region>:<account>:function:standupless-staging-*`, so new functions under the
  prefix are covered without a module change. The prefix must be non-empty: `function:*` and a `*`
  anywhere but the end fail validation. `lambda_zip_deploy` grants a prefix ARN as is, without an
  extra `<arn>:*`, because the trailing `*` already matches every version and alias.
- `codeartifact_read` defaults to the WebbPulse-Artifacts domain (`432410731887`, `webbpulse`, the
  five repositories) and the provider's region, so `codeartifact_read = {}` is the whole grant. It
  also grants the package ARNs, because the package-level read actions such as
  `GetPackageVersionAsset` authorize against `package/...`, not the repository. A test checks the
  actions and sids against the `codeartifact` module's `consumer_policy_statements`.
- `lambda_artifact_upload` encodes the bucket name WebbPulse-Platform gives the account's Lambda
  artifact bucket, `webbpulse-lambda-artifacts-<account>-<region>`, so this module is the one place
  outside Platform that knows it. It does not create the bucket. The deploy job's read of the zip
  stays in `lambda-api`'s `deploy_policy_json`.
- Terraform does not order a consumer's own policy changes after the module's attachments. A
  consumer that drops a grant the module now carries should add `depends_on` on
  `preset_policy_attachment_ids`, so a deploy running mid-apply is not briefly denied.
- Moving statements out of `policy_statements` into a preset or `managed_statements` keeps every
  grant live in one apply. A shrinking inline policy is updated only after the new attachments
  exist, and the inline policy has `create_before_destroy`, so when the last statement moves its
  delete also waits for them. That ordering reads the inline policy's recorded dependencies, which
  any apply on 2.52.0 or later writes; a workspace last applied on an older release should take the
  bump in one apply and the move in the next.
- `create_before_destroy` on the inline policy carries over to the role and the managed policies it
  depends on. IAM names are unique regardless of path, so changing only `role_path` now fails with
  `EntityAlreadyExists`: change `role_name` in the same apply.
- IAM caps the inline policies on a role at 10240 characters together and each managed policy at
  6144; the plan fails on either rather than the apply. Move large statement sets into
  `managed_statements` or a policy passed through `additional_policy_arns`. A role takes 10 managed
  policies by default, and a check warns when the module's presets, `managed_statements` and
  `additional_policy_arns` together exceed that.
- The GitHub side (`AWS_DEPLOY_ROLE_ARN`, `id-token: write`) is the consumer's to set.
