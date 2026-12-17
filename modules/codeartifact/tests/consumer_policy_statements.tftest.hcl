provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

variables {
  domain = "example"

  repositories = {
    "pypi-store" = {
      external_connections = ["public:pypi"]
    }
    "python" = {
      upstreams = ["pypi-store"]
    }
  }
}

override_resource {
  target          = aws_codeartifact_domain.this
  override_during = plan
  values = {
    arn   = "arn:aws:codeartifact:us-west-2:111122223333:domain/example"
    owner = "111122223333"
  }
}

override_resource {
  target          = aws_codeartifact_repository.tier0
  override_during = plan
  values = {
    arn = "arn:aws:codeartifact:us-west-2:111122223333:repository/example/pypi-store"
  }
}

override_resource {
  target          = aws_codeartifact_repository.tier1
  override_during = plan
  values = {
    arn = "arn:aws:codeartifact:us-west-2:111122223333:repository/example/python"
  }
}

override_data {
  target          = data.aws_codeartifact_repository_endpoint.this
  override_during = plan
  values = {
    repository_endpoint = "https://example-111122223333.d.codeartifact.us-west-2.amazonaws.com/pypi/python/"
  }
}

run "the_read_statement_grants_every_repository_and_package_arn" {
  command = plan

  assert {
    condition = jsonencode(output.consumer_policy_statements) == jsonencode([
      {
        Sid      = "CodeArtifactToken"
        Effect   = "Allow"
        Action   = ["codeartifact:GetAuthorizationToken"]
        Resource = ["arn:aws:codeartifact:us-west-2:111122223333:domain/example"]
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
          "arn:aws:codeartifact:us-west-2:111122223333:repository/example/pypi-store",
          "arn:aws:codeartifact:us-west-2:111122223333:repository/example/python",
          "arn:aws:codeartifact:us-west-2:111122223333:package/example/pypi-store/*",
          "arn:aws:codeartifact:us-west-2:111122223333:package/example/python/*",
        ]
      },
      {
        Sid       = "CodeArtifactBearerToken"
        Effect    = "Allow"
        Action    = ["sts:GetServiceBearerToken"]
        Resource  = ["*"]
        Condition = { StringEquals = { "sts:AWSServiceName" = "codeartifact.amazonaws.com" } }
      },
    ])
    error_message = "consumer_policy_statements must grant the read actions on every repository ARN and on every package/<domain>/<repository>/* ARN, because the package-level read actions authorize against the package."
  }

  assert {
    condition = jsonencode(output.consumer_resource_arns.packages) == jsonencode([
      "arn:aws:codeartifact:us-west-2:111122223333:package/example/pypi-store/*",
      "arn:aws:codeartifact:us-west-2:111122223333:package/example/python/*",
    ])
    error_message = "consumer_resource_arns must name the package ARN of every repository."
  }
}
