variables {
  role_name = "example-staging-github-actions-ci"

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

run "repository_renders_the_immutable_form_for_every_claim" {
  command = plan

  variables {
    repository = {
      owner        = "WebbPulse"
      owner_id     = 185014056
      name         = "ExampleRepo"
      id           = 987654321
      environments = ["staging", "production"]
      branches     = ["main"]
      pull_request = true
    }
  }

  assert {
    condition = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == [
      "repo:WebbPulse@185014056/ExampleRepo@987654321:environment:staging",
      "repo:WebbPulse@185014056/ExampleRepo@987654321:environment:production",
      "repo:WebbPulse@185014056/ExampleRepo@987654321:ref:refs/heads/main",
      "repo:WebbPulse@185014056/ExampleRepo@987654321:pull_request",
    ]
    error_message = "repository must render one owner@id/name@id subject per environment, branch and pull_request claim, in that order."
  }

  assert {
    condition     = jsonencode(output.subjects) == jsonencode(jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"])
    error_message = "The subjects output must list exactly what the trust policy admits."
  }

  assert {
    condition     = alltrue([for s in output.subjects : !startswith(s, "repo:WebbPulse/")])
    error_message = "repository must never render the plain repo:OWNER/NAME form: a freed owner name can be re-registered, and whoever takes it would pass that trust."
  }
}

run "a_single_rendered_subject_collapses_to_a_string" {
  command = plan

  variables {
    repository = {
      owner        = "WebbPulse"
      owner_id     = 185014056
      name         = "ExampleRepo"
      id           = 987654321
      environments = ["staging"]
    }
  }

  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == "repo:WebbPulse@185014056/ExampleRepo@987654321:environment:staging"
    error_message = "A single subject must render as a bare string, matching what IAM stores, so the plan stays empty after apply."
  }
}

run "explicit_subjects_merge_ahead_of_rendered_ones_without_duplicates" {
  command = plan

  variables {
    subjects = [
      "repo:WebbPulse/ExampleRepo:environment:staging",
      "repo:WebbPulse@185014056/ExampleRepo@987654321:environment:staging",
    ]
    repository = {
      owner        = "WebbPulse"
      owner_id     = 185014056
      name         = "ExampleRepo"
      id           = 987654321
      environments = ["staging"]
    }
  }

  assert {
    condition = jsonencode(output.subjects) == jsonencode([
      "repo:WebbPulse/ExampleRepo:environment:staging",
      "repo:WebbPulse@185014056/ExampleRepo@987654321:environment:staging",
    ])
    error_message = "Explicit subjects must come first and unchanged, and a rendered subject already listed there must not appear twice."
  }
}

run "explicit_subjects_alone_are_unchanged" {
  command = plan

  variables {
    subjects = ["repo:WebbPulse/ExampleRepo:environment:production"]
  }

  assert {
    condition     = jsondecode(aws_iam_role.this.assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == "repo:WebbPulse/ExampleRepo:environment:production"
    error_message = "A caller that passes only subjects must get the same trust policy as before repository existed."
  }
}

run "neither_subjects_nor_repository_is_rejected" {
  command = plan

  expect_failures = [var.subjects]
}

run "a_repository_with_no_claim_is_rejected" {
  command = plan

  variables {
    repository = {
      owner    = "WebbPulse"
      owner_id = 185014056
      name     = "ExampleRepo"
      id       = 987654321
    }
  }

  expect_failures = [var.repository]
}

run "a_wildcard_branch_is_rejected" {
  command = plan

  variables {
    repository = {
      owner    = "WebbPulse"
      owner_id = 185014056
      name     = "ExampleRepo"
      id       = 987654321
      branches = ["release/*"]
    }
  }

  expect_failures = [var.repository]
}

run "a_fractional_id_is_rejected" {
  command = plan

  variables {
    repository = {
      owner        = "WebbPulse"
      owner_id     = 1.5
      name         = "ExampleRepo"
      id           = 987654321
      environments = ["staging"]
    }
  }

  expect_failures = [var.repository]
}
