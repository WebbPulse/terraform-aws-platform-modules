variables {
  name = "example-test"

  artifact = {
    s3_bucket         = "example-test-lambda-artifacts"
    s3_key            = "lambda/example-test-api/bootstrap.zip"
    s3_object_version = ""
    source_code_hash  = "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
  }

  workers = {
    events = {
      handler     = "worker.sh"
      web_adapter = true
    }
    export = {
      handler = "app.jobs.export.handler"
    }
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

override_data {
  target = data.aws_lambda_function.api_live
  values = {
    version = "$LATEST"
  }
}

run "the_placeholder_needs_no_object_in_s3" {
  command = plan

  assert {
    condition = alltrue([
      for k in ["api", "events", "export"] :
      aws_lambda_function.ci_managed[k].s3_bucket == null && aws_lambda_function.ci_managed[k].s3_key == null && aws_lambda_function.ci_managed[k].s3_object_version == null
    ])
    error_message = "With the placeholder no function may read its bootstrap code from S3."
  }

  assert {
    condition = alltrue([
      for k in ["api", "events", "export"] :
      aws_lambda_function.ci_managed[k].filename == data.archive_file.placeholder[0].output_path && aws_lambda_function.ci_managed[k].source_code_hash == data.archive_file.placeholder[0].output_base64sha256
    ])
    error_message = "Every function must upload the placeholder zip with CreateFunction, hashed by the archive."
  }

  assert {
    condition     = strcontains(output.deploy_policy_json, "arn:aws:s3:::example-test-lambda-artifacts/lambda/example-test-api/*")
    error_message = "The deploy job must still read builds under the artifact key's directory."
  }
}

run "the_placeholder_package_is_the_executable_web_adapter_server" {
  command = plan

  assert {
    condition     = endswith(data.archive_file.placeholder[0].source_dir, "/lambda/placeholder/package") && data.archive_file.placeholder[0].output_file_mode == "0755"
    error_message = "The placeholder must be the module's on-disk package with run.sh executable; inline content sources lose the mode."
  }

  assert {
    condition     = fileexists("${path.module}/lambda/placeholder/package/run.sh") && strcontains(file("${path.module}/lambda/placeholder/package/run.sh"), "lambda_api_placeholder.py")
    error_message = "run.sh, the default handler, must exec the placeholder server."
  }
}

run "artifact_bootstrap_reads_the_seeded_object" {
  command = plan

  variables {
    bootstrap_package = "artifact"
  }

  assert {
    condition = alltrue([
      for k in ["api", "events", "export"] :
      aws_lambda_function.ci_managed[k].s3_bucket == "example-test-lambda-artifacts" && aws_lambda_function.ci_managed[k].s3_key == "lambda/example-test-api/bootstrap.zip" && aws_lambda_function.ci_managed[k].filename == null
    ])
    error_message = "bootstrap_package artifact must create every function from artifact unchanged."
  }

  assert {
    condition     = aws_lambda_function.ci_managed["api"].s3_object_version == null && aws_lambda_function.ci_managed["api"].source_code_hash == "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
    error_message = "An empty object version from an unversioned bucket must be dropped, and the hash passed through."
  }

  assert {
    condition     = length(data.archive_file.placeholder) == 0
    error_message = "No placeholder may be built when the artifact is the bootstrap."
  }
}

run "terraform_delivery_always_reads_the_artifact" {
  command = plan

  variables {
    code_delivery = "terraform"
  }

  assert {
    condition     = aws_lambda_function.terraform_managed["api"].s3_key == "lambda/example-test-api/bootstrap.zip" && aws_lambda_function.terraform_managed["api"].filename == null
    error_message = "terraform delivery must ignore bootstrap_package and take the artifact as the code of record."
  }

  assert {
    condition     = length(data.archive_file.placeholder) == 0
    error_message = "terraform delivery must build no placeholder."
  }
}

run "an_unknown_bootstrap_package_is_refused" {
  command = plan

  variables {
    bootstrap_package = "s3"
  }

  expect_failures = [var.bootstrap_package]
}
