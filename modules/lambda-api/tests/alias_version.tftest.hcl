mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
      name   = "us-west-2"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{}"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/example-test"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:us-west-2:123456789012:function:example-test"
      version = "3"
    }
  }

  mock_data "aws_lambda_function" {
    defaults = {
      version = "4"
    }
  }
}

variables {
  name = "example-test"

  artifact = {
    s3_bucket = "example-test-lambda-artifacts"
    s3_key    = "lambda/example-test-api/0123abcd.zip"
  }

  workers = {
    events = {
      handler       = "app.events.handler"
      extra_aliases = ["teams-escalation"]
    }
  }

  check_live_alias = false
  warm_ping        = false
  prune_versions   = false
}

run "ci_aliases_take_the_version_read_after_the_function_is_applied" {
  command = apply

  assert {
    condition = alltrue([
      for k in ["api/live", "events/live", "events/teams-escalation"] : aws_lambda_alias.ci_managed[k].function_version == "4"
    ])
    error_message = "A new ci_managed alias must take the published version read after its function is applied, not the function's own version, which a deploy publishing mid-apply makes stale."
  }

  assert {
    condition     = length(data.aws_lambda_function.ci_managed_published) == 2
    error_message = "Every ci_managed function must have its published version read."
  }
}

run "terraform_delivery_reads_no_published_version" {
  command = plan

  variables {
    code_delivery = "terraform"
  }

  assert {
    condition     = length(data.aws_lambda_function.ci_managed_published) == 0
    error_message = "With terraform delivery the module publishes the versions itself and must not read them back."
  }
}
