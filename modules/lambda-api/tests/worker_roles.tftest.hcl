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

run "without_a_role_every_address_and_name_stays_as_it_was" {
  command = plan

  variables {
    api_role = { dynamodb_access = { read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"] } }
    worker_role = {
      additional_policy_arns = { queues = "arn:aws:iam::123456789012:policy/app-queues" }
      inline_policies        = { extra = "{}" }
      dynamodb_access        = { read_only = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"] }
    }
    workers = {
      events = { handler = "app.events.handler" }
      jobs   = { handler = "app.jobs.handler" }
    }
  }

  assert {
    condition     = { for k, r in aws_iam_role.this : k => r.name } == { api = "example-test-api", worker = "example-test-worker" }
    error_message = "Workers without a role must keep the two roles at their addresses and names."
  }

  assert {
    condition     = toset(keys(aws_iam_role_policy.runtime)) == toset(["api", "worker"]) && keys(aws_iam_role_policy.inline) == ["worker/extra"] && keys(aws_iam_role_policy_attachment.additional) == ["worker/queues"]
    error_message = "Workers without a role must keep every role policy at its address."
  }

  assert {
    condition = { for k, p in aws_iam_policy.dynamodb_access : k => [p.name, p.description] } == {
      api    = ["example-test-api-dynamodb-access", "DynamoDB table grants of the example-test-api Lambda execution role, from api_role.dynamodb_access."]
      worker = ["example-test-worker-dynamodb-access", "DynamoDB table grants of the example-test-worker Lambda execution role, from worker_role.dynamodb_access."]
    }
    error_message = "A managed policy's name and description must not change: either one replaces the policy."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.runtime["worker"].policy).Statement[0].Resource) == 2 && length(jsondecode(aws_iam_role_policy.runtime["api"].policy).Statement[0].Resource) == 1
    error_message = "The shared role must write the workers' log groups and the api role only its own."
  }

  assert {
    condition     = alltrue([for w in output.workers : w.role_name == "example-test-worker"]) && output.worker_role_name == "example-test-worker"
    error_message = "Workers without a role must report the shared one."
  }
}

run "a_worker_with_a_role_runs_as_it_with_only_its_own_grants" {
  command = plan

  override_resource {
    target          = aws_iam_role.this["api"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/example-test-api" }
  }

  override_resource {
    target          = aws_iam_role.this["worker"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/example-test-worker" }
  }

  override_resource {
    target          = aws_iam_role.this["worker-accounts"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/example-test-worker-accounts" }
  }

  override_resource {
    target          = aws_iam_role.this["worker-integrations"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/legacy-integrations" }
  }

  variables {
    tracing_mode = "Active"
    vpc_config = {
      subnet_ids         = ["subnet-0123456789abcdef0"]
      security_group_ids = ["sg-0123456789abcdef0"]
    }
    worker_role = {
      secret_arns            = ["arn:aws:secretsmanager:us-west-2:123456789012:secret:shared-AbCdEf"]
      additional_policy_arns = { queues = "arn:aws:iam::123456789012:policy/app-queues" }
      dynamodb_access        = { read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"] }
    }
    workers = {
      events = { handler = "app.events.handler" }
      accounts = {
        handler = "app.accounts.handler"
        role    = {}
      }
      integrations = {
        handler = "app.integrations.handler"
        role = {
          name                   = "legacy-integrations"
          permissions_boundary   = "arn:aws:iam::123456789012:policy/boundary"
          secret_arns            = ["arn:aws:secretsmanager:us-west-2:123456789012:secret:integrations-AbCdEf"]
          kms_key_arns           = ["arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"]
          kms_via_services       = ["secretsmanager"]
          additional_policy_arns = { webhooks = "arn:aws:iam::123456789012:policy/webhooks" }
          inline_policies        = { invoke = "{}" }
          dynamodb_access = {
            read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-integrations"]
            read_only  = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users"]
          }
        }
      }
    }
  }

  assert {
    condition = { for k, f in aws_lambda_function.ci_managed : k => f.role } == {
      api          = "arn:aws:iam::123456789012:role/example-test-api"
      events       = "arn:aws:iam::123456789012:role/example-test-worker"
      accounts     = "arn:aws:iam::123456789012:role/example-test-worker-accounts"
      integrations = "arn:aws:iam::123456789012:role/legacy-integrations"
    }
    error_message = "Each worker with a role must run as it, and the rest as the shared role."
  }

  assert {
    condition     = aws_iam_role.this["worker-accounts"].name == "example-test-worker-accounts" && aws_iam_role.this["worker-integrations"].name == "legacy-integrations" && aws_iam_role.this["worker-integrations"].permissions_boundary == "arn:aws:iam::123456789012:policy/boundary"
    error_message = "A worker's role must default to <name>-worker-<key> and honour its own name and boundary."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.runtime["worker-accounts"].policy).Statement : s.Sid] == ["WriteOwnLogs", "WriteTraces", "ManageVpcNetworkInterfaces"]
    error_message = "An empty role must get the logs, tracing and VPC grants and inherit nothing from worker_role."
  }

  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.runtime["worker-integrations"].policy).Statement : s.Sid] == ["WriteOwnLogs", "WriteTraces", "ManageVpcNetworkInterfaces", "ReadSecrets", "DecryptWithKeys"]
    error_message = "A worker's role must render its own secrets and keys."
  }

  assert {
    condition     = one([for s in jsondecode(aws_iam_role_policy.runtime["worker-integrations"].policy).Statement : s if s.Sid == "ReadSecrets"]).Resource == ["arn:aws:secretsmanager:us-west-2:123456789012:secret:integrations-AbCdEf"]
    error_message = "A worker's role must read only its own secrets."
  }

  assert {
    condition     = local.role_log_function_keys["worker-integrations"] == ["integrations"] && local.role_log_function_keys["worker-accounts"] == ["accounts"]
    error_message = "A worker's role must write only its own function's logs."
  }

  assert {
    condition     = toset(local.role_log_function_keys["worker"]) == toset(["accounts", "events", "integrations"])
    error_message = "The shared role must keep log write for every worker, because a live version runs as it until the next publish."
  }

  assert {
    condition     = { for k, a in aws_iam_role_policy_attachment.additional : k => a.role } == { "worker/queues" = "example-test-worker", "worker-integrations/webhooks" = "legacy-integrations" } && aws_iam_role_policy.inline["worker-integrations/invoke"].name == "invoke"
    error_message = "additional_policy_arns and inline_policies must attach to the worker's own role only."
  }

  assert {
    condition     = { for k, a in aws_iam_role_policy_attachment.dynamodb_access : k => a.role } == { worker = "example-test-worker", "worker-integrations" = "legacy-integrations" }
    error_message = "dynamodb_access must attach to the role that declares it."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(output.dynamodb_access_policy_json["worker-integrations"]).Statement :
      !contains(s.Resource, "arn:aws:dynamodb:us-west-2:123456789012:table/example-test-users") || (s.Sid == "ReadSharedTables" && !contains(s.Action, "dynamodb:PutItem"))
    ])
    error_message = "A table the shared role writes must stay read only for a role that lists it read_only."
  }

  assert {
    condition     = { for k, w in output.workers : k => w.role_name } == { events = "example-test-worker", accounts = "example-test-worker-accounts", integrations = "legacy-integrations" }
    error_message = "workers[<key>].role_name must be the role the worker runs as."
  }

  assert {
    condition     = output.workers["integrations"].role_arn == "arn:aws:iam::123456789012:role/legacy-integrations" && output.worker_role_arn == "arn:aws:iam::123456789012:role/example-test-worker"
    error_message = "workers[<key>].role_arn must be the role the worker runs as, and worker_role_arn the shared one."
  }
}

run "the_shared_role_stays_when_every_worker_has_its_own" {
  command = plan

  variables {
    workers = {
      export = {
        handler = "app.export.handler"
        role    = {}
      }
    }
  }

  assert {
    condition     = toset(keys(aws_iam_role.this)) == toset(["api", "worker", "worker-export"])
    error_message = "The shared role must outlive the move, because the live version runs as it until the next publish."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.runtime["worker"].policy).Statement[0].Resource) == 1
    error_message = "The shared role's log statement must never be empty, which IAM rejects."
  }
}

run "a_role_change_reaches_the_settings_publisher" {
  command = plan

  override_resource {
    target          = aws_iam_role.this["worker-export"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/example-test-worker-export" }
  }

  variables {
    publish_settings_changes = true
    workers = {
      export = {
        handler = "app.export.handler"
        role    = {}
      }
    }
  }

  assert {
    condition     = local.versioned_settings["export"].role == "arn:aws:iam::123456789012:role/example-test-worker-export"
    error_message = "The publish trigger must follow the worker's own role, so moving a worker onto one goes live in that apply."
  }
}

run "an_adapter_worker_hands_http_api_its_integration" {
  command = plan

  override_resource {
    target          = aws_lambda_alias.ci_managed["integrations/live"]
    override_during = plan
    values = {
      invoke_arn = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-integrations:live/invocations"
    }
  }

  variables {
    web_adapter_layer_arn = "arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:27"
    workers = {
      integrations = {
        handler     = "integrations.sh"
        web_adapter = true
        role        = {}
      }
    }
  }

  assert {
    condition = output.workers["integrations"].http_api_integration == {
      lambda_function_name           = "example-test-integrations"
      lambda_invoke_arn              = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:example-test-integrations:live/invocations"
      lambda_qualifier               = "live"
      lambda_permission_statement_id = null
    }
    error_message = "http_api_integration must name the worker's alias, never the unqualified function."
  }
}

run "two_workers_cannot_name_the_same_role" {
  command = plan

  variables {
    workers = {
      export = { handler = "app.export.handler", role = { name = "one-role" } }
      import = { handler = "app.import.handler", role = { name = "one-role" } }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_role_cannot_take_the_shared_roles_name" {
  command = plan

  variables {
    workers = {
      export = { handler = "app.export.handler", role = { name = "example-test-worker" } }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_role_rejects_a_policy_that_is_not_an_arn" {
  command = plan

  variables {
    workers = {
      export = { handler = "app.export.handler", role = { additional_policy_arns = { tables = "app-tables" } } }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_role_rejects_a_full_kms_endpoint" {
  command = plan

  variables {
    workers = {
      export = { handler = "app.export.handler", role = { kms_via_services = ["secretsmanager.us-west-2.amazonaws.com"] } }
    }
  }

  expect_failures = [var.workers]
}

run "a_worker_role_rejects_an_index_arn" {
  command = plan

  variables {
    workers = {
      export = { handler = "app.export.handler", role = { dynamodb_access = { read_only = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-test-issues/index/by-team"] } } }
    }
  }

  expect_failures = [var.workers]
}
