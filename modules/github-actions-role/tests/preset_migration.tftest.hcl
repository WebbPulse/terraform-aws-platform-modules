provider "aws" {
  region                      = "us-west-2"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}

override_resource {
  target = aws_iam_role.this
  values = {
    id        = "carmodpicker-staging-github-actions-ci"
    arn       = "arn:aws:iam::123456789012:role/carmodpicker-staging-github-actions-ci"
    unique_id = "AROAEXAMPLEROLEID0001"
  }
}

override_resource {
  target = aws_iam_role_policy.this
}

override_resource {
  target = aws_iam_policy.this
}

override_resource {
  target = aws_iam_role_policy_attachment.this
}

variables {
  role_name = "carmodpicker-staging-github-actions-ci"
  subjects  = ["repo:WebbPulse/CarModPicker:pull_request"]

  create_oidc_provider = false
  oidc_provider_arn    = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}

run "before_the_move_codeartifact_lives_in_the_inline_policy" {
  command = apply

  variables {
    policy_statements = [
      {
        sid       = "CodeArtifactToken"
        actions   = ["codeartifact:GetAuthorizationToken"]
        resources = ["arn:aws:codeartifact:us-west-2:432410731887:domain/webbpulse"]
      },
      {
        sid       = "EcrAuth"
        actions   = ["ecr:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 1 && length(aws_iam_role_policy_attachment.this) == 0
    error_message = "The starting point must be the pre-preset shape: one inline policy and no managed attachments."
  }
}

run "moving_every_statement_to_a_preset_removes_the_inline_policy_and_keeps_the_role" {
  command = plan

  plan_options {
    refresh = false
  }

  variables {
    policy_statements = []
    codeartifact_read = { region = "us-west-2" }
  }

  assert {
    condition     = length(aws_iam_role_policy.this) == 0
    error_message = "With every statement moved to a preset the inline policy must go, because IAM rejects a policy with an empty Statement array."
  }

  assert {
    condition     = keys(aws_iam_role_policy_attachment.this) == ["codeartifact_read"]
    error_message = "The preset must arrive as one managed policy attachment in the same plan that removes the inline policy."
  }

  assert {
    condition     = aws_iam_role.this.unique_id == "AROAEXAMPLEROLEID0001"
    error_message = "The move must not replace the role: a new role has a new unique ID, and every in-flight session on the old one is cut off."
  }

  assert {
    condition     = keys(output.preset_policy_attachment_ids) == ["codeartifact_read"]
    error_message = "preset_policy_attachment_ids must keep its shape, a map keyed by preset name, so consumers ordering their own changes after it keep working."
  }
}

run "a_partial_move_keeps_the_inline_policy_in_place_with_the_remaining_statements" {
  command = plan

  plan_options {
    refresh = false
  }

  variables {
    policy_statements = [
      {
        sid       = "EcrAuth"
        actions   = ["ecr:GetAuthorizationToken"]
        resources = ["*"]
      },
    ]
    codeartifact_read = { region = "us-west-2" }
  }

  assert {
    condition     = one(aws_iam_role_policy.this[*].name) == "deploy-permissions"
    error_message = "A partial move must keep the inline policy at the same address and name, so it is updated in place rather than replaced."
  }

  assert {
    condition     = [for s in jsondecode(one(aws_iam_role_policy.this[*].policy)).Statement : s.Sid] == ["EcrAuth"]
    error_message = "Only the statements left in policy_statements may remain inline; the moved one now lives in the preset."
  }

  assert {
    condition     = keys(aws_iam_role_policy_attachment.this) == ["codeartifact_read"]
    error_message = "The preset attachment must be planned alongside the shrinking inline policy."
  }

  assert {
    condition     = aws_iam_role.this.unique_id == "AROAEXAMPLEROLEID0001"
    error_message = "A partial move must not replace the role."
  }
}
