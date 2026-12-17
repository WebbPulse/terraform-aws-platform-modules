mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:us-west-2:123456789012:function:mock"
      invoke_arn = "arn:aws:apigateway:us-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:us-west-2:123456789012:function:mock/invocations"
    }
  }

  mock_resource "aws_lambda_function_url" {
    defaults = {
      function_url = "https://mocklogin.lambda-url.us-west-2.on.aws/"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/mock"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/mock"
    }
  }

  mock_resource "aws_cloudfront_function" {
    defaults = {
      arn = "arn:aws:cloudfront::123456789012:function/mock"
    }
  }

  mock_resource "aws_lambda_invocation" {
    defaults = {
      result = "{\"public_key_pem\":\"-----BEGIN PUBLIC KEY-----\\nMOCK\\n-----END PUBLIC KEY-----\\n\"}"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "us-west-2"
    }
  }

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

  mock_data "aws_kms_alias" {
    defaults = {
      arn            = "arn:aws:kms:us-west-2:123456789012:alias/aws/ssm"
      target_key_arn = "arn:aws:kms:us-west-2:123456789012:key/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
      target_key_id  = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
    }
  }
}

variables {
  name           = "example-staging"
  cookie_domain  = "staging.example.com"
  site_host      = "www.staging.example.com"
  allowed_emails = ["owner@example.com"]
}

run "without_handlers_only_the_single_gate_function_exists" {
  command = apply

  assert {
    condition     = length(aws_cloudfront_function.handler) == 0
    error_message = "viewer_request_handlers defaults to empty, so an existing caller gains no function."
  }

  assert {
    condition     = length(output.viewer_request_function_arns) == 0 && length(output.spa_frontend_access_gates) == 0
    error_message = "Both per-key outputs are empty maps when no handler is configured."
  }

  assert {
    condition     = aws_cloudfront_function.gate.name == "example-staging-access-gate" && aws_cloudfront_function.gate.key_value_store_associations == null
    error_message = "The single gate function keeps its name and gains no KeyValueStore association."
  }
}

run "each_handler_gets_its_own_gate_function_and_spa_frontend_object" {
  command = apply

  variables {
    viewer_request_handlers = {
      dashboard = {
        handler_js = "function appHandler(event) { event.request.uri = '/dashboard' + event.request.uri; return event.request; }"
      }
      status = {
        handler_js           = "import cf from 'cloudfront';\nasync function appHandler(event) { var slug = await cf.kvs().get(event.request.headers.host.value); event.request.uri = '/' + slug + event.request.uri; return event.request; }"
        key_value_store_arns = ["arn:aws:cloudfront::123456789012:key-value-store/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"]
      }
      plain = {}
    }
  }

  assert {
    condition     = toset(keys(aws_cloudfront_function.handler)) == toset(["dashboard", "status", "plain"])
    error_message = "One function per handler key."
  }

  assert {
    condition     = aws_cloudfront_function.handler["status"].name == "example-staging-access-gate-status" && aws_cloudfront_function.handler["status"].runtime == "cloudfront-js-2.0"
    error_message = "Handler functions are named <name>-access-gate-<key> on the 2.0 runtime, which KeyValueStore access needs."
  }

  assert {
    condition     = aws_cloudfront_function.handler["status"].key_value_store_associations == toset(["arn:aws:cloudfront::123456789012:key-value-store/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"])
    error_message = "The status function must be associated with its KeyValueStore."
  }

  assert {
    condition     = aws_cloudfront_function.handler["dashboard"].key_value_store_associations == null
    error_message = "A handler without a store gets no association."
  }

  assert {
    condition     = startswith(aws_cloudfront_function.handler["status"].code, "import cf from 'cloudfront';") && strcontains(aws_cloudfront_function.handler["status"].code, "async function handler(event)")
    error_message = "The handler's import must be the first line of the function, ahead of the gate."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.handler["plain"].code, "function appHandler(event) { return event.request; }")
    error_message = "An entry without handler_js runs the pass-through handler."
  }

  assert {
    condition     = !strcontains(aws_cloudfront_function.gate.code, "cf.kvs()") && !strcontains(aws_cloudfront_function.gate.code, "/dashboard")
    error_message = "The single gate function is untouched by the per-key handlers."
  }

  assert {
    condition     = output.viewer_request_function_arns["status"] == aws_cloudfront_function.handler["status"].arn
    error_message = "viewer_request_function_arns maps each key to its function."
  }

  assert {
    condition     = output.spa_frontend_access_gates["status"].viewer_request_function_arn == aws_cloudfront_function.handler["status"].arn && output.spa_frontend_access_gates["status"].key_group_id == output.key_group_id && output.spa_frontend_access_gates["status"].login_origin_domain_name == output.login_origin_domain_name
    error_message = "Each spa_frontend_access_gates entry is spa_frontend_access_gate with that key's function, sharing the key group and login origin."
  }
}

run "a_second_key_value_store_on_one_function_is_rejected" {
  command = plan

  variables {
    viewer_request_handlers = {
      status = {
        key_value_store_arns = [
          "arn:aws:cloudfront::123456789012:key-value-store/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0",
          "arn:aws:cloudfront::123456789012:key-value-store/1f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0",
        ]
      }
    }
  }

  expect_failures = [var.viewer_request_handlers]
}

run "a_key_value_store_that_is_not_an_arn_is_rejected" {
  command = plan

  variables {
    viewer_request_handlers = {
      status = {
        key_value_store_arns = ["status-hosts"]
      }
    }
  }

  expect_failures = [var.viewer_request_handlers]
}

run "a_key_that_overflows_the_function_name_is_rejected" {
  command = plan

  variables {
    viewer_request_handlers = {
      "a-very-long-handler-key-that-cannot-fit-in-the-cloudfront-name" = {}
    }
  }

  expect_failures = [var.viewer_request_handlers]
}

run "an_uppercase_key_is_rejected" {
  command = plan

  variables {
    viewer_request_handlers = {
      Status = {}
    }
  }

  expect_failures = [var.viewer_request_handlers]
}

run "an_existing_single_distribution_gate" {
  command = apply
}

run "adding_handlers_keeps_the_signing_key_key_group_and_single_function" {
  command = plan

  variables {
    viewer_request_handlers = {
      status = {
        key_value_store_arns = ["arn:aws:cloudfront::123456789012:key-value-store/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"]
      }
    }
  }

  assert {
    condition     = output.signing_key_pair_id == run.an_existing_single_distribution_gate.signing_key_pair_id
    error_message = "Adding viewer_request_handlers must not replace the CloudFront public key: the key pair id would change for every consumer."
  }

  assert {
    condition     = output.key_group_id == run.an_existing_single_distribution_gate.key_group_id
    error_message = "Adding viewer_request_handlers must not replace the key group."
  }

  assert {
    condition     = output.viewer_request_function_arn == run.an_existing_single_distribution_gate.viewer_request_function_arn
    error_message = "Adding viewer_request_handlers must not replace the existing viewer-request function."
  }
}
