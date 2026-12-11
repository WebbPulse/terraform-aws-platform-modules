variables {
  name = "example-test"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "lambda/example-test-api/0123abcd.zip"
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

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_resource {
  target          = aws_cloudwatch_log_group.this
  override_during = plan
  values = {
    arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/example"
  }
}

override_resource {
  target          = aws_lambda_function.ci_managed
  override_during = plan
  values = {
    arn = "arn:aws:lambda:us-west-2:123456789012:function:example"
  }
}

override_resource {
  target          = aws_lambda_alias.ci_managed
  override_during = plan
  values = {
    arn = "arn:aws:lambda:us-west-2:123456789012:function:example:alias"
  }
}

override_data {
  target = data.aws_lambda_function.api_live
  values = {
    version = "$LATEST"
  }
}

run "no_dynamodb_policy_by_default" {
  command = plan

  variables {
    workers = {
      export = {
        handler = "app.export.handler"
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.dynamodb_access) == 0 && length(aws_iam_role_policy_attachment.dynamodb_access) == 0
    error_message = "dynamodb_access must be opt-in on both roles: an existing caller names no table and must see no new policy or attachment."
  }

  assert {
    condition     = output.dynamodb_access_policy_json == {}
    error_message = "With no table named the policy output must be empty."
  }
}

run "each_role_gets_its_own_managed_policy_with_the_tier_actions" {
  command = plan

  variables {
    workers = {
      export = {
        handler = "app.export.handler"
      }
    }

    api_role = {
      dynamodb_access = {
        read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues"]
        read_only  = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"]
      }
    }

    worker_role = {
      dynamodb_access = {
        streams = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues"]
      }
    }
  }

  assert {
    condition     = aws_iam_policy.dynamodb_access["api"].name == "example-test-api-dynamodb-access" && aws_iam_policy.dynamodb_access["worker"].name == "example-test-worker-dynamodb-access"
    error_message = "Each role's grant must live in its own managed policy named <role name>-dynamodb-access, outside the role's 10,240-character inline budget."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.dynamodb_access["api"].role == "example-test-api" && aws_iam_role_policy_attachment.dynamodb_access["worker"].role == "example-test-worker"
    error_message = "Each managed policy must attach to the role whose dynamodb_access it renders."
  }

  assert {
    condition = jsondecode(aws_iam_policy.dynamodb_access["api"].policy).Statement == [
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
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/index/*",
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
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users/index/*",
        ]
      },
    ]
    error_message = "The api role's policy must carry read_write and read_only statements on each table and its indexes, with the same fixed action sets lambda-function renders."
  }

  assert {
    condition = jsondecode(aws_iam_policy.dynamodb_access["worker"].policy).Statement == [
      {
        Sid      = "ReadTableStreams"
        Effect   = "Allow"
        Action   = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator"]
        Resource = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/stream/*"]
      },
      {
        Sid      = "ListStreams"
        Effect   = "Allow"
        Action   = ["dynamodb:ListStreams"]
        Resource = ["*"]
      },
    ]
    error_message = "A worker reading a stream through a lambda-event-source mapping must get the stream read grant on <table>/stream/*, so a cutover onto a worker alias does not depend on a hand written statement."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.runtime["api"].policy) == jsondecode(jsonencode({ Version = "2012-10-17", Statement = [{ Sid = "WriteOwnLogs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = ["arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/example:*"] }] }))
    error_message = "dynamodb_access must not touch the lambda-api-runtime inline policy, so turning it on plans no change to the existing grants."
  }
}

run "the_union_of_several_domains_needs_no_cleanup" {
  command = plan

  variables {
    api_role = {
      dynamodb_access = {
        read_write = [
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues",
        ]
        read_only = [
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues",
          "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users",
        ]
      }
    }
  }

  assert {
    condition     = jsondecode(aws_iam_policy.dynamodb_access["api"].policy).Statement[0].Resource == ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues", "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/index/*"]
    error_message = "A table named twice in read_write must be granted once."
  }

  assert {
    condition     = jsondecode(aws_iam_policy.dynamodb_access["api"].policy).Statement[1].Resource == ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users", "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users/index/*"]
    error_message = "A table one domain writes and another reads must be granted read_write only, leaving read_only with the tables nobody writes."
  }

  assert {
    condition     = length(aws_iam_policy.dynamodb_access) == 1
    error_message = "Without workers there is no worker role, so only the api role gets a policy."
  }
}

run "a_worker_role_without_workers_creates_nothing" {
  command = plan

  variables {
    worker_role = {
      dynamodb_access = {
        read_only = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"]
      }
    }
  }

  assert {
    condition     = length(aws_iam_policy.dynamodb_access) == 0
    error_message = "worker_role.dynamodb_access must not create a policy when there is no worker role to attach it to."
  }
}

run "an_oversized_policy_fails_the_plan" {
  command = plan

  variables {
    api_role = {
      dynamodb_access = {
        read_write = [for i in range(40) : "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-a-long-table-name-${i}"]
      }
    }
  }

  expect_failures = [aws_iam_policy.dynamodb_access]
}

run "an_index_arn_is_rejected_on_the_api_role" {
  command = plan

  variables {
    api_role = {
      dynamodb_access = {
        read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/index/by-team"]
      }
    }
  }

  expect_failures = [var.api_role]
}

run "a_stream_arn_is_rejected_on_the_worker_role" {
  command = plan

  variables {
    worker_role = {
      dynamodb_access = {
        streams = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/stream/2026-09-17T00:00:00.000"]
      }
    }
  }

  expect_failures = [var.worker_role]
}
