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
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/webbpulse-mail-ses-forwarder"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn = "arn:aws:ssm:us-west-2:123456789012:parameter/webbpulse-mail/forwarder/routes"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/webbpulse-mail-ses-forwarder"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:us-west-2:123456789012:function:webbpulse-mail-ses-forwarder"
    }
  }
}

variables {
  name                 = "webbpulse-mail"
  mail_bucket_name     = "webbpulse-mail-inbound"
  mail_object_prefix   = "inbound/"
  from_address         = "forwarder@webbpulse.com"
  from_label           = "webbpulse"
  default_destinations = ["personal@gmail.com"]
  routes = {
    "tyler@webbpulse.com" = ["personal@gmail.com"]
    "@example.com"        = ["other@gmail.com"]
  }
}

run "the_function_is_named_from_name_and_runs_python_on_arm" {
  command = apply

  assert {
    condition     = aws_lambda_function.this.function_name == "webbpulse-mail-ses-forwarder" && aws_iam_role.this.name == "webbpulse-mail-ses-forwarder"
    error_message = "The function and its role must be named <name>-ses-forwarder so two forwarders in one account never collide."
  }

  assert {
    condition     = aws_cloudwatch_log_group.this.name == "/aws/lambda/webbpulse-mail-ses-forwarder"
    error_message = "The log group must be /aws/lambda/ plus the exact function name, or Lambda writes to a group the module does not manage and that never expires."
  }

  assert {
    condition     = aws_lambda_function.this.runtime == "python3.13" && aws_lambda_function.this.architectures == tolist(["arm64"]) && aws_lambda_function.this.handler == "forwarder.handler"
    error_message = "The forwarder runs forwarder.handler on python3.13, arm64."
  }

  assert {
    condition     = output.function_arn == "arn:aws:lambda:us-west-2:123456789012:function:webbpulse-mail-ses-forwarder"
    error_message = "function_arn is what the PLAT-113 receipt rule's Lambda action names."
  }
}

run "the_environment_carries_the_runtime_settings" {
  command = apply

  assert {
    condition = aws_lambda_function.this.environment[0].variables == tomap({
      MAIL_BUCKET            = "webbpulse-mail-inbound"
      MAIL_PREFIX            = "inbound/"
      ROUTES_PARAMETER       = "/webbpulse-mail/forwarder/routes"
      ROUTES_TTL_SECONDS     = "60"
      FROM_ADDRESS           = "forwarder@webbpulse.com"
      FROM_LABEL             = "webbpulse"
      CONFIGURATION_SET_NAME = ""
      MAX_MESSAGE_BYTES      = "41943040"
      TRUSTED_SENDER_DOMAINS = ""
      STORE_ONLY_ADDRESSES   = ""
    })
    error_message = "The environment must name the bucket, prefix, routes parameter, cache TTL, From address and label, configuration set and size limit the handler reads, and carry no destinations, which live in SSM."
  }
}

run "the_routing_document_is_seeded_and_left_to_the_operator" {
  command = apply

  assert {
    condition     = aws_ssm_parameter.routes.name == "/webbpulse-mail/forwarder/routes" && aws_ssm_parameter.routes.type == "String"
    error_message = "The routing parameter defaults to /<name>/forwarder/routes and is a plain String."
  }

  assert {
    condition = jsondecode(aws_ssm_parameter.routes.insecure_value) == {
      routes = {
        "tyler@webbpulse.com" = ["personal@gmail.com"]
        "@example.com"        = ["other@gmail.com"]
      }
      default = ["personal@gmail.com"]
    }
    error_message = "The seed must be {routes, default} built from the routes and default_destinations inputs, the shape the handler parses."
  }
}

run "the_routes_parameter_name_can_be_overridden" {
  command = apply

  variables {
    routes_parameter_name = "/mail/routes"
  }

  assert {
    condition     = aws_ssm_parameter.routes.name == "/mail/routes" && aws_lambda_function.this.environment[0].variables["ROUTES_PARAMETER"] == "/mail/routes"
    error_message = "An explicit routes_parameter_name names the parameter and reaches the handler."
  }
}

run "the_role_is_least_privilege" {
  command = apply

  assert {
    condition = jsondecode(aws_iam_role_policy.this.policy).Statement == [
      {
        Sid      = "WriteOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:us-west-2:123456789012:log-group:/aws/lambda/webbpulse-mail-ses-forwarder:*"
      },
      {
        Sid      = "ReadInboundMessages"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "arn:aws:s3:::webbpulse-mail-inbound/inbound/*"
      },
      {
        Sid      = "ReadRoutes"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = "arn:aws:ssm:us-west-2:123456789012:parameter/webbpulse-mail/forwarder/routes"
      },
      {
        Sid      = "SendAsTheForwardingIdentity"
        Effect   = "Allow"
        Action   = ["ses:SendRawEmail"]
        Resource = ["arn:aws:ses:us-west-2:123456789012:identity/webbpulse.com"]
      },
    ]
    error_message = "The role may write its own logs, read objects under the inbound prefix, read the routing parameter and send raw mail as the forwarding domain identity, and nothing else."
  }
}

run "a_configuration_set_kms_key_and_explicit_identity_widen_the_grant_exactly" {
  command = apply

  variables {
    sending_identity              = "forwarder@webbpulse.com"
    configuration_set_name        = "mail-forwarding"
    mail_bucket_kms_key_arn       = "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"
    additional_send_resource_arns = ["arn:aws:ses:us-west-2:123456789012:identity/personal@gmail.com"]
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.this.policy).Statement[3].Resource == [
      "arn:aws:ses:us-west-2:123456789012:identity/forwarder@webbpulse.com",
      "arn:aws:ses:us-west-2:123456789012:configuration-set/mail-forwarding",
      "arn:aws:ses:us-west-2:123456789012:identity/personal@gmail.com",
    ]
    error_message = "ses:SendRawEmail must cover the sending identity, the configuration set and any listed sandbox recipient identities, in that order."
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.this.policy).Statement[4] == {
      Sid      = "DecryptInboundMessages"
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"
    }
    error_message = "A KMS key adds kms:Decrypt on that key alone."
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables["CONFIGURATION_SET_NAME"] == "mail-forwarding"
    error_message = "The configuration set reaches the handler."
  }
}

run "ses_may_invoke_only_from_this_account" {
  command = apply

  assert {
    condition     = aws_lambda_permission.ses.principal == "ses.amazonaws.com" && aws_lambda_permission.ses.source_account == "123456789012" && aws_lambda_permission.ses.action == "lambda:InvokeFunction"
    error_message = "SES must be allowed to invoke the function only on behalf of this account, so another account's receipt rule cannot."
  }

  assert {
    condition     = aws_lambda_permission.ses.source_arn == null
    error_message = "With no receipt_rule_arn the permission is not narrowed to one rule."
  }
}

run "a_receipt_rule_arn_narrows_the_permission" {
  command = apply

  variables {
    receipt_rule_arn = "arn:aws:ses:us-west-2:123456789012:receipt-rule-set/inbound:receipt-rule/webbpulse-com"
  }

  assert {
    condition     = aws_lambda_permission.ses.source_arn == "arn:aws:ses:us-west-2:123456789012:receipt-rule-set/inbound:receipt-rule/webbpulse-com"
    error_message = "receipt_rule_arn becomes the permission's source_arn."
  }
}
