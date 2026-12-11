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

run "the_runtime_policy_grants_only_the_own_log_groups_by_default" {
  command = plan

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.runtime["api"].policy).Statement : s.Sid] == ["WriteOwnLogs"]
    error_message = "Without tracing, VPC, secrets or keys the runtime policy must only grant the log group."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.runtime["api"].policy).Statement[0].Resource == ["arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/example:*"]
    error_message = "The log grant must cover the function's own log group streams."
  }
}

run "tracing_vpc_secrets_and_keys_add_their_grants" {
  command = plan

  variables {
    tracing_mode = "Active"
    vpc_config = {
      subnet_ids         = ["subnet-0123456789abcdef0"]
      security_group_ids = ["sg-0123456789abcdef0"]
    }
    api_role = {
      secret_arns  = ["arn:aws:secretsmanager:us-west-2:123456789012:secret:app-AbCdEf"]
      kms_key_arns = ["arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"]
    }
    workers = {
      export = { handler = "app.export.handler" }
    }
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.runtime["api"].policy).Statement : s.Sid] == ["WriteOwnLogs", "WriteTraces", "ManageVpcNetworkInterfaces", "ReadSecrets", "DecryptWithKeys"]
    error_message = "Tracing, VPC, secrets and keys must each add their statement to the API role."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.runtime["worker"].policy).Statement : s.Sid] == ["WriteOwnLogs", "WriteTraces", "ManageVpcNetworkInterfaces"]
    error_message = "The worker role must not inherit the API role's secrets and keys."
  }
}

run "additional_policy_arns_and_inline_policies_attach_per_role" {
  command = plan

  variables {
    api_role = {
      name                   = "legacy-api-role"
      additional_policy_arns = { tables = "arn:aws:iam::123456789012:policy/app-tables" }
      inline_policies        = { queue = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sqs:SendMessage", Resource = "*" }] }) }
    }
    worker_role = {
      additional_policy_arns = { stream = "arn:aws:iam::aws:policy/service-role/AWSLambdaKinesisExecutionRole" }
    }
    workers = {
      stream = { handler = "app.stream.handler" }
    }
  }

  assert {
    condition     = aws_iam_role.this["api"].name == "legacy-api-role"
    error_message = "api_role.name must override the role name."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.additional["api/tables"].role == "legacy-api-role" && aws_iam_role_policy_attachment.additional["worker/stream"].role == "example-test-worker"
    error_message = "additional_policy_arns must attach to their own role."
  }

  assert {
    condition     = aws_iam_role_policy.inline["api/queue"].name == "queue"
    error_message = "inline_policies must become named inline policies on their role."
  }
}

run "the_deploy_policy_covers_code_versions_every_alias_and_the_artifact_prefix" {
  command = plan

  variables {
    workers = {
      stream = {
        handler       = "app.stream.handler"
        extra_aliases = ["orders"]
      }
    }
  }

  assert {
    condition     = [for s in jsondecode(output.deploy_policy_json).Statement : s.Sid] == ["PublishCode", "MoveAliases", "ReadArtifacts"]
    error_message = "The deploy policy must publish code, move aliases and read artifacts, and nothing else."
  }

  assert {
    condition     = contains(jsondecode(output.deploy_policy_json).Statement[0].Action, "lambda:UpdateFunctionCode") && contains(jsondecode(output.deploy_policy_json).Statement[0].Action, "lambda:PublishVersion")
    error_message = "The deploy policy must allow UpdateFunctionCode and PublishVersion."
  }

  assert {
    condition     = length(jsondecode(output.deploy_policy_json).Statement[1].Resource) == 5
    error_message = "UpdateAlias must cover both functions and all three aliases, extra aliases included."
  }

  assert {
    condition     = jsondecode(output.deploy_policy_json).Statement[2].Resource == "arn:aws:s3:::example-test-lambda-artifacts/lambda/example-test-api/*"
    error_message = "The artifact grant must be scoped to the bootstrap key's directory."
  }
}

run "the_deploy_prefix_can_be_set" {
  command = plan

  variables {
    deploy_artifact_s3_prefix = "lambda/"
  }

  assert {
    condition     = jsondecode(output.deploy_policy_json).Statement[2].Resource == "arn:aws:s3:::example-test-lambda-artifacts/lambda/*"
    error_message = "deploy_artifact_s3_prefix must replace the derived prefix."
  }
}

run "the_deploy_policy_is_built_from_function_names_not_resource_arns" {
  command = plan

  variables {
    workers = {
      stream = {
        handler       = "app.stream.handler"
        extra_aliases = ["orders"]
      }
    }
  }

  assert {
    condition = jsondecode(output.deploy_policy_json).Statement[0].Resource == [
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-api",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-api:*",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-stream",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-stream:*",
    ]
    error_message = "GetFunction and the other deploy actions must be granted on ARNs built from the function names, bare and :*, so a function that does not exist yet answers ResourceNotFoundException instead of AccessDeniedException."
  }

  assert {
    condition = jsondecode(output.deploy_policy_json).Statement[1].Resource == [
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-api",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-stream",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-api:live",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-stream:live",
      "arn:aws:lambda:us-west-2:123456789012:function:example-test-stream:orders",
    ]
    error_message = "The alias grant must name each function and each alias from deploy_targets."
  }

  assert {
    condition     = !contains(jsondecode(output.deploy_policy_json).Statement[0].Resource, "arn:aws:lambda:us-west-2:123456789012:function:example")
    error_message = "The deploy policy must not use the function resource ARNs."
  }
}

run "kms_via_services_conditions_the_decrypt_grant" {
  command = plan

  variables {
    api_role = {
      kms_key_arns     = ["arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"]
      kms_via_services = ["secretsmanager", "dynamodb"]
    }
    workers = {
      export = { handler = "app.export.handler" }
    }
    worker_role = {
      kms_key_arns = ["arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"]
    }
  }

  assert {
    condition     = one([for s in jsondecode(aws_iam_role_policy.runtime["api"].policy).Statement : s if s.Sid == "DecryptWithKeys"]).Condition == { StringEquals = { "kms:ViaService" = ["secretsmanager.us-west-2.amazonaws.com", "dynamodb.us-west-2.amazonaws.com"] } }
    error_message = "kms_via_services must condition Decrypt on kms:ViaService for each service in the current region."
  }

  assert {
    condition     = !can(one([for s in jsondecode(aws_iam_role_policy.runtime["worker"].policy).Statement : s if s.Sid == "DecryptWithKeys"]).Condition)
    error_message = "Without kms_via_services the Decrypt grant must stay unconditioned."
  }
}

run "kms_via_services_rejects_a_full_endpoint" {
  command = plan

  variables {
    api_role = {
      kms_key_arns     = ["arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"]
      kms_via_services = ["secretsmanager.us-west-2.amazonaws.com"]
    }
  }

  expect_failures = [var.api_role]
}
