variables {
  function_name = "example-staging-api"

  runtime = "python3.13"
  handler = "app.lambda_handler.handler"

  code = {
    filename         = "placeholder.zip"
    source_code_hash = "3q2+7w=="
  }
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


run "no_policy_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_role_policy.dynamodb_access) == 0
    error_message = "dynamodb_access must be opt-in: an existing caller that names no table must see no new policy and no plan change."
  }

  assert {
    condition     = output.dynamodb_access_policy_json == null
    error_message = "The policy output must be null when no table is named, so a consumer cannot attach an empty document."
  }
}

run "each_tier_renders_its_fixed_actions_on_the_table_and_its_indexes" {
  command = plan

  variables {
    dynamodb_access = {
      read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
      read_only  = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users"]
      streams    = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
    }
  }

  assert {
    condition     = length(aws_iam_role_policy.dynamodb_access) == 1 && aws_iam_role_policy.dynamodb_access[0].name == "dynamodb-access"
    error_message = "Naming a table must create exactly one inline policy, named dynamodb-access by default."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.dynamodb_access[0].policy).Statement == [
      {
        Sid    = "ReadWriteOwnTables"
        Effect = "Allow"
        Action = [
          "dynamodb:BatchGetItem",
          "dynamodb:BatchWriteItem",
          "dynamodb:ConditionCheckItem",
          "dynamodb:DeleteItem",
          "dynamodb:DescribeTable",
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:Query",
          "dynamodb:Scan",
          "dynamodb:TransactGetItems",
          "dynamodb:TransactWriteItems",
          "dynamodb:UpdateItem",
        ]
        Resource = [
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues/index/*",
        ]
      },
      {
        Sid    = "ReadSharedTables"
        Effect = "Allow"
        Action = [
          "dynamodb:BatchGetItem",
          "dynamodb:DescribeTable",
          "dynamodb:GetItem",
          "dynamodb:Query",
          "dynamodb:Scan",
        ]
        Resource = [
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/index/*",
        ]
      },
      {
        Sid      = "ReadTableStreams"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator"]
        Resource = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues/stream/*"]
      },
      {
        Sid      = "ListStreams"
        Effect   = "Allow"
        Action   = ["dynamodb:ListStreams"]
        Resource = ["*"]
      },
    ]
    error_message = "Each tier must render its fixed action set: read_write and read_only on the table and /index/*, streams on /stream/* with ListStreams on * because it takes no resource. The action lists match what every product hand writes today, so a migration plans only a policy move."
  }

  assert {
    condition     = jsondecode(output.dynamodb_access_policy_json) == jsondecode(aws_iam_role_policy.dynamodb_access[0].policy)
    error_message = "The output must be the document attached to the role, so a second role granted from it gets the same access."
  }
}

run "a_read_only_table_already_read_write_is_granted_once" {
  command = plan

  variables {
    dynamodb_access = {
      read_write = [
        "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues",
        "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues",
      ]
      read_only = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.dynamodb_access[0].policy).Statement : s.Sid] == ["ReadWriteOwnTables"]
    error_message = "A table in both tiers must be granted read_write only, so a list built from several domains needs no cleanup, and an emptied read_only tier must drop its statement rather than render one with no resource."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.dynamodb_access[0].policy).Statement[0].Resource) == 2
    error_message = "A table listed twice must be granted once."
  }
}

run "only_the_named_tiers_render" {
  command = plan

  variables {
    dynamodb_access = {
      read_only = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users"]
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.dynamodb_access[0].policy).Statement : s.Sid] == ["ReadSharedTables"]
    error_message = "A read_only-only grant must not carry write or stream statements."
  }
}

run "the_policy_name_can_adopt_a_hand_written_policy" {
  command = plan

  variables {
    dynamodb_access_policy_name = "domain-tables"
    dynamodb_access = {
      read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
    }
  }

  assert {
    condition     = aws_iam_role_policy.dynamodb_access[0].name == "domain-tables"
    error_message = "dynamodb_access_policy_name must name the inline policy, so a moved block from a hand written policy plans an in place update."
  }
}

run "an_index_arn_is_rejected" {
  command = plan

  variables {
    dynamodb_access = {
      read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues/index/by-team"]
    }
  }

  expect_failures = [var.dynamodb_access]
}

run "a_stream_arn_is_rejected" {
  command = plan

  variables {
    dynamodb_access = {
      streams = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues/stream/2026-09-17T00:00:00.000"]
    }
  }

  expect_failures = [var.dynamodb_access]
}

run "a_bare_table_name_is_rejected" {
  command = plan

  variables {
    dynamodb_access = {
      read_only = ["example-staging-users"]
    }
  }

  expect_failures = [var.dynamodb_access]
}

run "an_invalid_policy_name_is_rejected" {
  command = plan

  variables {
    dynamodb_access_policy_name = "dynamodb access"
  }

  expect_failures = [var.dynamodb_access_policy_name]
}
