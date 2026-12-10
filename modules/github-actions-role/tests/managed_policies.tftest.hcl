variables {
  role_name = "example-staging-github-actions-deploy"
  subjects  = ["repo:WebbPulse/ExampleRepo:environment:production"]

  create_oidc_provider = false
  oidc_provider_arn    = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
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

run "moving_presets_out_of_the_inline_policy_keeps_every_statement" {
  command = plan

  variables {
    policy_statements = [
      {
        sid       = "CodeArtifactToken"
        actions   = ["codeartifact:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
    lambda_image_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"]
    }
    ecr_push = {
      repository_arns      = ["arn:aws:ecr:us-west-2:123456789012:repository/example-staging/api"]
      pull_repository_arns = ["arn:aws:ecr:us-west-2:432410731887:repository/webbpulse/python-lambda-base"]
    }
    spa_deploy = {
      bucket_arns       = ["arn:aws:s3:::example-staging-frontend"]
      distribution_arns = ["arn:aws:cloudfront::123456789012:distribution/E1ABCDEFGHIJKL"]
    }
  }

  assert {
    condition     = jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement == [{ Effect = "Allow", Action = "codeartifact:GetAuthorizationToken", Resource = "*", Sid = "CodeArtifactToken" }]
    error_message = "The inline policy must keep exactly the rendered policy_statements."
  }

  assert {
    condition     = sort(keys(aws_iam_policy.this)) == tolist(["ecr_push", "lambda_image_deploy", "lambda_zip_deploy", "spa_deploy"])
    error_message = "Each enabled preset must render into its own managed policy."
  }

  assert {
    condition     = sort(keys(aws_iam_role_policy_attachment.this)) == sort(keys(aws_iam_policy.this))
    error_message = "Every managed policy the module creates must be attached to the role."
  }

  assert {
    condition = sort(flatten([for p in values(aws_iam_policy.this) : [for s in jsondecode(p.policy).Statement : s.Sid]])) == sort([
      "LambdaImageDeploy", "LambdaSmokeInvoke", "LambdaZipDeploy", "EcrAuth", "EcrPush", "EcrPull", "SpaSync", "SpaInvalidate",
    ])
    error_message = "The managed policies together must carry every preset statement, each exactly once, so the role's effective permissions match the old single inline policy."
  }
}

run "a_preset_with_a_large_statement_set_stays_under_the_inline_limit" {
  command = plan

  variables {
    policy_statements = [
      for i in range(28) : {
        sid       = "ArtifactObjects${i}"
        actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        resources = ["arn:aws:s3:::example-staging-lambda-artifacts-${i}/releases/*", "arn:aws:s3:::example-staging-lambda-artifacts-${i}/builds/*"]
      }
    ]
    lambda_image_deploy = {
      function_arns = [for i in range(10) : "arn:aws:lambda:us-west-2:123456789012:function:example-staging-image-${i}"]
    }
    lambda_zip_deploy = {
      function_arns = [for i in range(16) : "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker-${i}"]
    }
  }

  assert {
    condition     = length(one(aws_iam_role_policy.this[*].policy)) <= 10240
    error_message = "With the presets in managed policies, a large policy_statements set must fit IAM's 10240-character inline limit."
  }

  assert {
    condition     = length(one(aws_iam_role_policy.this[*].policy)) + length(aws_iam_policy.this["lambda_image_deploy"].policy) + length(aws_iam_policy.this["lambda_zip_deploy"].policy) > 10240
    error_message = "The fixture must be large enough that the old single inline policy would have exceeded IAM's inline limit, or it proves nothing."
  }
}

run "an_inline_policy_over_the_limit_fails_the_plan" {
  command = plan

  variables {
    policy_statements = [
      for i in range(60) : {
        sid       = "ArtifactObjects${i}"
        actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        resources = ["arn:aws:s3:::example-staging-lambda-artifacts-${i}/releases/*", "arn:aws:s3:::example-staging-lambda-artifacts-${i}/builds/*"]
      }
    ]
  }

  expect_failures = [aws_iam_role_policy.this]
}

run "a_managed_policy_over_the_limit_fails_the_plan" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = [for i in range(60) : "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker-${i}"]
    }
  }

  expect_failures = [aws_iam_policy.this]
}

run "managed_statements_render_into_their_own_attached_policy" {
  command = plan

  variables {
    managed_statements = [
      {
        sid       = "CodeArtifactRead"
        actions   = ["codeartifact:ReadFromRepository"]
        resources = ["arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/python"]
      },
    ]
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "managed_statements must not create an inline policy."
  }

  assert {
    condition     = aws_iam_policy.this["managed_statements"].name == "example-staging-github-actions-deploy-managed-statements"
    error_message = "managed_statements must land in a policy named <role_name>-managed-statements."
  }

  assert {
    condition     = jsondecode(aws_iam_policy.this["managed_statements"].policy).Statement == [{ Effect = "Allow", Action = "codeartifact:ReadFromRepository", Resource = "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/python", Sid = "CodeArtifactRead" }]
    error_message = "managed_statements must render exactly as policy_statements would."
  }

  assert {
    condition     = keys(aws_iam_role_policy_attachment.this) == ["managed_statements"]
    error_message = "The managed_statements policy must be attached to the role."
  }
}

run "managed_statements_sharing_a_sid_are_rejected" {
  command = plan

  variables {
    managed_statements = [
      {
        sid       = "Same"
        actions   = ["s3:GetObject"]
        resources = ["*"]
      },
      {
        sid       = "Same"
        actions   = ["s3:PutObject"]
        resources = ["*"]
      },
    ]
  }

  expect_failures = [var.managed_statements]
}

run "additional_policy_arns_are_attached_in_order" {
  command = plan

  variables {
    additional_policy_arns = [
      "arn:aws:iam::123456789012:policy/example-staging-artifacts",
      "arn:aws:iam::aws:policy/ReadOnlyAccess",
    ]
  }

  assert {
    condition     = [for a in aws_iam_role_policy_attachment.additional : a.policy_arn] == ["arn:aws:iam::123456789012:policy/example-staging-artifacts", "arn:aws:iam::aws:policy/ReadOnlyAccess"]
    error_message = "Every additional_policy_arns entry must be attached to the role, in list order."
  }

  assert {
    condition     = alltrue([for a in aws_iam_role_policy_attachment.additional : a.role == "example-staging-github-actions-deploy"])
    error_message = "Additional policies must be attached to the deploy role."
  }
}

run "an_additional_policy_arn_that_is_not_a_policy_is_rejected" {
  command = plan

  variables {
    additional_policy_arns = ["arn:aws:iam::123456789012:role/example-staging-github-actions-deploy"]
  }

  expect_failures = [var.additional_policy_arns]
}

run "a_repeated_additional_policy_arn_is_rejected" {
  command = plan

  variables {
    additional_policy_arns = [
      "arn:aws:iam::aws:policy/ReadOnlyAccess",
      "arn:aws:iam::aws:policy/ReadOnlyAccess",
    ]
  }

  expect_failures = [var.additional_policy_arns]
}

run "more_attachments_than_the_default_quota_warn" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
    additional_policy_arns = [for i in range(10) : "arn:aws:iam::123456789012:policy/example-${i}"]
  }

  expect_failures = [check.attached_policy_count]
}

run "preset_policy_attachment_ids_names_every_module_attachment" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
    spa_deploy = {
      bucket_arns = ["arn:aws:s3:::example-staging-frontend"]
    }
    managed_statements = [
      {
        sid       = "ReadParameters"
        actions   = ["ssm:GetParameter"]
        resources = ["arn:aws:ssm:us-west-2:123456789012:parameter/example/*"]
      },
    ]
    additional_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
  }

  assert {
    condition     = sort(keys(output.preset_policy_attachment_ids)) == tolist(["lambda_zip_deploy", "managed_statements", "spa_deploy"])
    error_message = "preset_policy_attachment_ids must carry one entry per managed policy the module creates, keyed like managed_policy_arns, and none for additional_policy_arns."
  }
}

run "preset_policy_attachment_ids_is_empty_without_presets" {
  command = plan

  variables {
    policy_statements = [
      {
        sid       = "EcrAuth"
        actions   = ["ecr:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
  }

  assert {
    condition     = output.preset_policy_attachment_ids == {}
    error_message = "With no preset and no managed_statements there is no module attachment to order after."
  }
}
