variables {
  role_name = "example-staging-github-actions-deploy"
  subjects  = ["repo:WebbPulse/ExampleRepo:environment:staging"]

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

run "codeartifact_reader_contract" {
  command = plan

  module {
    source = "../codeartifact"
  }

  variables {
    domain = "webbpulse"
    repositories = {
      python = {}
    }
  }

  override_resource {
    target          = aws_codeartifact_domain.this
    override_during = plan
    values = {
      arn   = "arn:aws:codeartifact:us-west-2:432410731887:domain/webbpulse"
      owner = "432410731887"
    }
  }

  override_resource {
    target          = aws_codeartifact_repository.tier0
    override_during = plan
    values = {
      arn = "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/python"
    }
  }

  override_data {
    target          = data.aws_codeartifact_repository_endpoint.this
    override_during = plan
    values = {
      repository_endpoint = "https://webbpulse-432410731887.d.codeartifact.us-west-2.amazonaws.com/pypi/python/"
    }
  }
}

run "the_defaults_render_exactly_the_hand_written_product_statements" {
  command = plan

  variables {
    codeartifact_read = {}
  }

  assert {
    condition = jsondecode(aws_iam_policy.this["codeartifact_read"].policy).Statement == [
      {
        Sid      = "CodeArtifactToken"
        Effect   = "Allow"
        Action   = "codeartifact:GetAuthorizationToken"
        Resource = "arn:aws:codeartifact:us-west-2:432410731887:domain/webbpulse"
      },
      {
        Sid    = "CodeArtifactRead"
        Effect = "Allow"
        Action = [
          "codeartifact:DescribePackageVersion",
          "codeartifact:DescribeRepository",
          "codeartifact:GetPackageVersionAsset",
          "codeartifact:GetPackageVersionReadme",
          "codeartifact:GetRepositoryEndpoint",
          "codeartifact:ListPackageVersionAssets",
          "codeartifact:ListPackageVersionDependencies",
          "codeartifact:ListPackageVersions",
          "codeartifact:ListPackages",
          "codeartifact:ReadFromRepository",
        ]
        Resource = [
          "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/npm",
          "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/npm-store",
          "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/pypi-store",
          "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/python",
          "arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/shared",
          "arn:aws:codeartifact:us-west-2:432410731887:package/webbpulse/npm/*",
          "arn:aws:codeartifact:us-west-2:432410731887:package/webbpulse/npm-store/*",
          "arn:aws:codeartifact:us-west-2:432410731887:package/webbpulse/pypi-store/*",
          "arn:aws:codeartifact:us-west-2:432410731887:package/webbpulse/python/*",
          "arn:aws:codeartifact:us-west-2:432410731887:package/webbpulse/shared/*",
        ]
      },
      {
        Sid       = "CodeArtifactBearerToken"
        Effect    = "Allow"
        Action    = "sts:GetServiceBearerToken"
        Resource  = "*"
        Condition = { StringEquals = { "sts:AWSServiceName" = "codeartifact.amazonaws.com" } }
      },
    ]
    error_message = "codeartifact_read = {} must render the three statements Standupless, CarModPicker, Portfolio, Site and Terraform write by hand, on the shared domain in the provider's region, so a product switching to it keeps exactly its permissions."
  }

  assert {
    condition     = aws_iam_policy.this["codeartifact_read"].name == "example-staging-github-actions-deploy-codeartifact-read" && keys(aws_iam_role_policy_attachment.this) == ["codeartifact_read"]
    error_message = "The CodeArtifact preset must render into one attached managed policy named after the role and the preset."
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "The CodeArtifact preset must not create an inline policy."
  }
}

run "the_read_statements_match_the_codeartifact_module_reader_contract" {
  command = plan

  variables {
    codeartifact_read = {
      repositories = ["python"]
    }
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_policy.this["codeartifact_read"].policy).Statement : {
        Sid       = s.Sid
        Effect    = s.Effect
        Action    = flatten([s.Action])
        Resource  = flatten([s.Resource])
        Condition = try(s.Condition, null)
      }
      ]) == jsonencode([
      for s in run.codeartifact_reader_contract.consumer_policy_statements : {
        Sid       = s.Sid
        Effect    = s.Effect
        Action    = flatten([s.Action])
        Resource  = flatten([s.Resource])
        Condition = try(s.Condition, null)
      }
    ])
    error_message = "The preset must render exactly the codeartifact module's consumer_policy_statements, whole statements including every repository and package ARN, so the reader contract has one definition."
  }
}

run "overrides_reach_every_arn" {
  command = plan

  variables {
    codeartifact_read = {
      domain_owner = "111122223333"
      domain       = "example"
      region       = "eu-west-1"
      repositories = ["python"]
    }
  }

  assert {
    condition = [for s in jsondecode(aws_iam_policy.this["codeartifact_read"].policy).Statement : s.Resource] == [
      "arn:aws:codeartifact:eu-west-1:111122223333:domain/example",
      [
        "arn:aws:codeartifact:eu-west-1:111122223333:repository/example/python",
        "arn:aws:codeartifact:eu-west-1:111122223333:package/example/python/*",
      ],
      "*",
    ]
    error_message = "domain_owner, domain, region and repositories must each reach the domain, repository and package ARNs."
  }
}

run "the_preset_joins_the_other_presets_without_touching_them" {
  command = plan

  variables {
    codeartifact_read = {}
    lambda_zip_deploy = {
      function_arns = ["arn:aws:lambda:us-west-2:123456789012:function:example-staging-api"]
    }
    policy_statements = [
      {
        sid       = "ReadParameters"
        actions   = ["ssm:GetParameter"]
        resources = ["arn:aws:ssm:us-west-2:123456789012:parameter/example/*"]
      },
    ]
  }

  assert {
    condition     = sort(keys(aws_iam_policy.this)) == tolist(["codeartifact_read", "lambda_zip_deploy"])
    error_message = "The CodeArtifact preset must get its own managed policy next to the other presets."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_policy.this["lambda_zip_deploy"].policy).Statement : keys(s)] == [["Action", "Effect", "Resource", "Sid"]]
    error_message = "Statements of presets without a condition must render no Condition key, so their policies plan no change."
  }

  assert {
    condition     = [for s in jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement : s.Sid] == ["ReadParameters"]
    error_message = "The inline policy must keep only the hand-written statements."
  }
}

run "an_arn_as_a_repository_is_rejected" {
  command = plan

  variables {
    codeartifact_read = {
      repositories = ["arn:aws:codeartifact:us-west-2:432410731887:repository/webbpulse/python"]
    }
  }

  expect_failures = [var.codeartifact_read]
}

run "an_empty_repository_list_is_rejected" {
  command = plan

  variables {
    codeartifact_read = {
      repositories = []
    }
  }

  expect_failures = [var.codeartifact_read]
}

run "a_duplicate_repository_is_rejected" {
  command = plan

  variables {
    codeartifact_read = {
      repositories = ["python", "python"]
    }
  }

  expect_failures = [var.codeartifact_read]
}

run "a_short_domain_owner_is_rejected" {
  command = plan

  variables {
    codeartifact_read = {
      domain_owner = "43241073188"
    }
  }

  expect_failures = [var.codeartifact_read]
}

run "an_invalid_region_is_rejected" {
  command = plan

  variables {
    codeartifact_read = {
      region = "uswest2"
    }
  }

  expect_failures = [var.codeartifact_read]
}
