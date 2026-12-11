variables {
  issues = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"
  users  = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users"
}

run "no_table_renders_no_policy" {
  command = plan

  assert {
    condition     = !output.enabled && output.json == null
    error_message = "With no table named the module must report disabled and render null, so a caller creates nothing."
  }
}

run "each_tier_renders_its_fixed_actions" {
  command = plan

  variables {
    access = {
      read_write = [var.issues]
      read_only  = [var.users]
      streams    = [var.issues]
    }
  }

  assert {
    condition = jsondecode(output.json) == {
      Version = "2012-10-17"
      Statement = [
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
          Resource = [var.issues, "${var.issues}/index/*"]
        },
        {
          Sid      = "ReadSharedTables"
          Effect   = "Allow"
          Action   = ["dynamodb:BatchGetItem", "dynamodb:DescribeTable", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]
          Resource = [var.users, "${var.users}/index/*"]
        },
        {
          Sid      = "ReadTableStreams"
          Effect   = "Allow"
          Action   = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator"]
          Resource = ["${var.issues}/stream/*"]
        },
        {
          Sid      = "ListStreams"
          Effect   = "Allow"
          Action   = ["dynamodb:ListStreams"]
          Resource = ["*"]
        },
      ]
    }
    error_message = "Each tier must render its fixed actions on the table and its indexes, and streams must add ListStreams on *."
  }
}

run "read_write_wins_and_duplicates_collapse" {
  command = plan

  variables {
    access = {
      read_write = [var.issues, var.issues]
      read_only  = [var.issues, var.users, var.users]
    }
  }

  assert {
    condition     = [for s in jsondecode(output.json).Statement : s.Resource] == [[var.issues, "${var.issues}/index/*"], [var.users, "${var.users}/index/*"]]
    error_message = "A table in both lists must be granted read_write only, and repeated ARNs must appear once."
  }
}

run "a_single_tier_renders_only_its_statements" {
  command = plan

  variables {
    access = {
      streams = [var.users]
    }
  }

  assert {
    condition     = output.enabled && [for s in jsondecode(output.json).Statement : s.Sid] == ["ReadTableStreams", "ListStreams"]
    error_message = "An empty tier must render no statement."
  }
}

run "null_access_falls_back_to_no_tables" {
  command = plan

  variables {
    access = null
  }

  assert {
    condition     = !output.enabled && output.json == null
    error_message = "A null access must behave like the empty default rather than fail on attribute access."
  }
}
