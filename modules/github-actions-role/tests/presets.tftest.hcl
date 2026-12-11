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

run "no_presets_leaves_the_policy_exactly_as_the_statements_render_it" {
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
    condition     = jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement == [{ Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*", Sid = "EcrAuth" }]
    error_message = "With every preset null the inline policy must be exactly the rendered policy_statements, so an existing caller plans no change."
  }
}

run "the_lambda_preset_grants_deploy_and_defaults_invoke_to_the_same_functions" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "A preset alone, with no policy_statements, must create no inline policy: preset statements live in their own managed policy."
  }

  assert {
    condition     = keys(aws_iam_policy.this) == ["lambda_image_deploy"] && aws_iam_policy.this["lambda_image_deploy"].name == "example-staging-github-actions-deploy-lambda-image-deploy"
    error_message = "The Lambda preset must render into one managed policy named after the role and the preset."
  }

  assert {
    condition     = keys(aws_iam_role_policy_attachment.this) == ["lambda_image_deploy"] && aws_iam_role_policy_attachment.this["lambda_image_deploy"].role == "example-staging-github-actions-deploy"
    error_message = "The preset's managed policy must be attached to the deploy role."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_image_deploy"].policy).Statement :
      s.Sid == "LambdaImageDeploy" && contains(s.Action, "lambda:UpdateFunctionCode") && contains(s.Action, "lambda:GetFunctionCodeSigningConfig") && s.Resource == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
    ])
    error_message = "The Lambda preset must grant the image deploy actions on exactly the given functions."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_image_deploy"].policy).Statement :
      s.Sid == "LambdaSmokeInvoke" && s.Action == "lambda:InvokeFunction" && s.Resource == "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"
    ])
    error_message = "With invoke_function_arns null the smoke invoke grant must cover the deployed functions."
  }
}

run "an_empty_invoke_list_drops_the_invoke_statement" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = []
    }
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.this["lambda_image_deploy"].policy).Statement) == 1
    error_message = "An empty invoke_function_arns must grant no lambda:InvokeFunction at all."
  }
}

run "the_zip_preset_grants_exactly_the_alias_deploy_actions_on_each_function_and_its_qualifiers" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = [
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker",
      ]
    }
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement == [
      {
        Sid    = "LambdaZipDeploy"
        Effect = "Allow"
        Action = [
          "lambda:GetFunction",
          "lambda:GetFunctionConfiguration",
          "lambda:UpdateFunctionCode",
          "lambda:PublishVersion",
          "lambda:GetAlias",
          "lambda:UpdateAlias",
        ]
        Resource = [
          "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
          "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:*",
          "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker",
          "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker:*",
        ]
      },
    ]
    error_message = "The zip preset must add one LambdaZipDeploy statement granting exactly the six deploy and alias actions on each function and its :* qualifiers, with no wildcard function and no invoke."
  }
}

run "the_zip_preset_defaults_to_adding_nothing" {
  command = plan

  variables {
    policy_statements = [
      {
        sid       = "CodeArtifactToken"
        actions   = ["codeartifact:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
  }

  assert {
    condition     = jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement == [{ Effect = "Allow", Action = "codeartifact:GetAuthorizationToken", Resource = "*", Sid = "CodeArtifactToken" }]
    error_message = "With lambda_zip_deploy unset the inline policy must be exactly the rendered policy_statements, so an existing caller plans no change."
  }

  assert {
    condition     = length(aws_iam_policy.this) == 0 && length(aws_iam_role_policy_attachment.this) == 0
    error_message = "With every preset null and no managed_statements the module must create and attach no managed policy."
  }
}

run "no_statements_and_no_presets_still_create_no_policy" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "With every preset null and no policy_statements the module must create no inline policy, exactly as before the zip preset existed."
  }

  assert {
    condition     = length(aws_iam_policy.this) == 0
    error_message = "With every preset null the module must create no managed policy."
  }
}

run "a_qualified_zip_function_arn_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:*"]
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}

run "an_empty_zip_function_list_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = []
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}

run "the_ecr_preset_grants_auth_push_and_pull_without_set_repository_policy" {
  command = plan

  variables {
    ecr_push = {
      repository_arns      = ["arn:aws:ecr:us-west-2:123456789012:repository/example-staging/api"]
      pull_repository_arns = ["arn:aws:ecr:us-west-2:432410731887:repository/webbpulse/python-lambda-base"]
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.this["ecr_push"].policy).Statement : s.Sid] == ["EcrAuth", "EcrPush", "EcrPull"]
    error_message = "The ECR preset must add the auth, push and pull statements in that order."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.this["ecr_push"].policy).Statement :
      s.Sid != "EcrAuth" || (s.Action == "ecr:GetAuthorizationToken" && s.Resource == "*")
    ])
    error_message = "ecr:GetAuthorizationToken has no resource-level permissions, so it must be granted on *."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.this["ecr_push"].policy).Statement :
      s.Sid != "EcrPush" || (contains(s.Action, "ecr:PutImage") && !contains(s.Action, "ecr:SetRepositoryPolicy"))
    ])
    error_message = "The push statement must grant ecr:PutImage and must not grant ecr:SetRepositoryPolicy, which lets the role rewrite who can pull."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.this["ecr_push"].policy).Statement :
      s.Sid != "EcrPull" || (!contains(s.Action, "ecr:PutImage") && s.Resource == "arn:aws:ecr:us-west-2:432410731887:repository/webbpulse/python-lambda-base")
    ])
    error_message = "The pull statement must be read only and name the pull repositories alone."
  }
}

run "the_spa_preset_grants_the_bucket_its_objects_and_the_invalidation" {
  command = plan

  variables {
    spa_deploy = {
      bucket_arns       = ["arn:aws:s3:::example-staging-frontend"]
      distribution_arns = ["arn:aws:cloudfront::123456789012:distribution/E1ABCDEFGHIJKL"]
    }
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["spa_deploy"].policy).Statement :
      s.Sid == "SpaSync" && s.Resource == ["arn:aws:s3:::example-staging-frontend", "arn:aws:s3:::example-staging-frontend/*"] && contains(s.Action, "s3:DeleteObject")
    ])
    error_message = "The SPA preset must grant the sync actions on the bucket and every object in it, since ListBucket is a bucket action and the object actions need the /* form."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["spa_deploy"].policy).Statement :
      s.Sid == "SpaInvalidate" && s.Resource == "arn:aws:cloudfront::123456789012:distribution/E1ABCDEFGHIJKL"
    ])
    error_message = "The SPA preset must grant the invalidation on the given distribution."
  }
}

run "presets_leave_the_inline_policy_to_hand_written_statements" {
  command = plan

  variables {
    policy_statements = [
      {
        sid       = "CodeArtifactToken"
        actions   = ["codeartifact:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
    spa_deploy = {
      bucket_arns = ["arn:aws:s3:::example-staging-frontend"]
    }
  }

  assert {
    condition     = [for s in jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement : s.Sid] == ["CodeArtifactToken"]
    error_message = "The inline policy must carry policy_statements alone; preset statements belong in their managed policy."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.this["spa_deploy"].policy).Statement : s.Sid] == ["SpaSync"]
    error_message = "An empty distribution_arns must add no invalidation statement to the SPA preset's managed policy."
  }
}

run "a_hand_written_sid_matching_a_preset_sid_is_accepted" {
  command = plan

  variables {
    policy_statements = [
      {
        sid       = "LambdaZipDeploy"
        actions   = ["lambda:UpdateAlias"]
        resources = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-other:*"]
      },
    ]
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  assert {
    condition     = jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement[0].Sid == "LambdaZipDeploy" && jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement[0].Sid == "LambdaZipDeploy"
    error_message = "Sids only need to be unique within one policy document, and the preset now lives in its own document, so a matching hand written sid must plan."
  }
}

run "a_qualified_function_arn_is_rejected" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:live"]
    }
  }

  expect_failures = [var.lambda_image_deploy]
}

run "a_bucket_object_arn_is_rejected" {
  command = plan

  variables {
    spa_deploy = {
      bucket_arns = ["arn:aws:s3:::example-staging-frontend/*"]
    }
  }

  expect_failures = [var.spa_deploy]
}

run "a_repository_url_is_rejected" {
  command = plan

  variables {
    ecr_push = {
      repository_arns = ["123456789012.dkr.ecr.us-west-2.amazonaws.com/example-staging/api"]
    }
  }

  expect_failures = [var.ecr_push]
}

run "presets_do_not_touch_the_trust_policy" {
  command = plan

  variables {
    ecr_push = {
      repository_arns = ["arn:aws:ecr:us-west-2:123456789012:repository/example-staging/api"]
    }
  }

  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == "repo:WebbPulse/ExampleRepo:environment:production"
    error_message = "The presets only add permission statements; the trust subjects must render exactly as before."
  }
}

run "the_zip_preset_grants_smoke_invoke_on_each_listed_function_and_its_qualifiers" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api", "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"]
      invoke_function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement[1] == {
      Sid      = "LambdaSmokeInvoke"
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api", "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:*"]
    }
    error_message = "invoke_function_arns must add one LambdaSmokeInvoke statement to the zip preset's policy, on exactly the listed functions and their :* qualifiers, so an alias smoke invoke is allowed."
  }

  assert {
    condition     = length(jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement) == 2 && keys(aws_iam_policy.this) == ["lambda_zip_deploy"]
    error_message = "The zip smoke invoke must live in the zip preset's managed policy, without enabling any other preset."
  }
}

run "the_zip_preset_grants_no_invoke_when_invoke_function_arns_is_omitted" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement : s.Sid] == ["LambdaZipDeploy"]
    error_message = "With invoke_function_arns omitted the zip preset must grant no invoke, so a caller that predates the input plans no change."
  }
}

run "the_zip_preset_grants_no_invoke_for_an_empty_invoke_list" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = []
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement : s.Sid] == ["LambdaZipDeploy"]
    error_message = "An empty invoke_function_arns must grant no lambda:InvokeFunction at all."
  }
}

run "a_qualified_zip_invoke_arn_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:live"]
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}

run "a_duplicate_zip_invoke_arn_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api", "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}

run "an_image_deploy_prefix_wildcard_is_granted_as_given" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns = [
        "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
      ]
    }
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_image_deploy"].policy).Statement :
      s.Sid == "LambdaImageDeploy" && s.Resource == [
        "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
      ]
    ])
    error_message = "A trailing-wildcard function prefix must be accepted next to an exact ARN and granted unchanged."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_image_deploy"].policy).Statement :
      s.Sid == "LambdaSmokeInvoke" && contains(s.Resource, "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*")
    ])
    error_message = "With invoke_function_arns null the smoke invoke grant must reuse the prefix wildcard."
  }
}

run "a_bare_image_deploy_function_wildcard_is_rejected" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:*"]
    }
  }

  expect_failures = [var.lambda_image_deploy]
}

run "a_mid_name_image_deploy_wildcard_is_rejected" {
  command = plan

  variables {
    lambda_image_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:a*b"]
    }
  }

  expect_failures = [var.lambda_image_deploy]
}

run "a_zip_deploy_prefix_wildcard_is_not_given_a_redundant_qualifier" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = [
        "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
      ]
      invoke_function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*"]
    }
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement :
      s.Sid == "LambdaZipDeploy" && s.Resource == [
        "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api",
        "arn:aws:lambda:us-west-2:123456789012:function:example-staging-api:*",
      ]
    ])
    error_message = "A zip deploy prefix wildcard must be granted as is, since it already matches qualifiers, while exact ARNs keep their :* entry."
  }

  assert {
    condition = anytrue([
      for s in jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement :
      s.Sid == "LambdaSmokeInvoke" && s.Resource == "arn:aws:lambda:us-west-2:123456789012:function:standupless-staging-*"
    ])
    error_message = "A zip invoke prefix wildcard must be granted as is, without a redundant :* entry."
  }
}

run "a_bare_zip_deploy_function_wildcard_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:*"]
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}

run "a_mid_name_zip_deploy_wildcard_is_rejected" {
  command = plan

  variables {
    lambda_zip_deploy = {
      function_arns        = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
      invoke_function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:a*b"]
    }
  }

  expect_failures = [var.lambda_zip_deploy]
}
