variables {
  function_name = "example-staging-worker"

  runtime = "python3.13"
  handler = "run.sh"

  code = {
    s3_bucket        = "example-staging-lambda-artifacts"
    s3_key           = "lambda/example-staging-worker/bootstrap.zip"
    source_code_hash = "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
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

run "by_default_the_function_is_created_from_code_unchanged" {
  command = plan

  assert {
    condition     = aws_lambda_function.this.s3_bucket == "example-staging-lambda-artifacts" && aws_lambda_function.this.s3_key == "lambda/example-staging-worker/bootstrap.zip" && aws_lambda_function.this.filename == null
    error_message = "With bootstrap_package left at code the function must read exactly the package code names, so existing consumers plan no change."
  }

  assert {
    condition     = aws_lambda_function.this.source_code_hash == "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
    error_message = "code.source_code_hash must reach the function unchanged by default."
  }

  assert {
    condition     = length(module.placeholder) == 0
    error_message = "No placeholder may be built unless bootstrap_package asks for it."
  }
}

run "the_placeholder_needs_no_code_and_no_object_in_s3" {
  command = plan

  variables {
    bootstrap_package = "placeholder"
    code              = null
  }

  assert {
    condition     = aws_lambda_function.this.s3_bucket == null && aws_lambda_function.this.s3_key == null && aws_lambda_function.this.s3_object_version == null && aws_lambda_function.this.image_uri == null
    error_message = "With the placeholder the function must not read its bootstrap code from S3."
  }

  assert {
    condition     = aws_lambda_function.this.filename == module.placeholder[0].output_path && aws_lambda_function.this.source_code_hash == module.placeholder[0].output_base64sha256
    error_message = "The function must upload the module-built placeholder zip with CreateFunction, hashed by the archive."
  }

  assert {
    condition     = endswith(module.placeholder[0].output_path, "/.build/lambda-function-example-staging-worker.zip")
    error_message = "Each function must zip to its own file so several instances in one root never write the same path."
  }

  assert {
    condition     = endswith(module.placeholder[0].source_dir, "/lambda/placeholder/package") && module.placeholder[0].output_file_mode == "0755"
    error_message = "The placeholder must be the shared on-disk package with run.sh executable; inline content sources lose the mode."
  }
}

run "code_is_required_unless_the_placeholder_is_used" {
  command = plan

  variables {
    code = null
  }

  expect_failures = [var.code]
}

run "the_placeholder_refuses_a_code_object" {
  command = plan

  variables {
    bootstrap_package = "placeholder"
  }

  expect_failures = [var.code]
}

run "the_placeholder_refuses_an_image_function" {
  command = plan

  variables {
    bootstrap_package = "placeholder"
    package_type      = "Image"
    runtime           = null
    handler           = null
    code              = null
  }

  expect_failures = [var.bootstrap_package]
}

run "an_unknown_bootstrap_package_is_refused" {
  command = plan

  variables {
    bootstrap_package = "artifact"
  }

  expect_failures = [var.bootstrap_package]
}
