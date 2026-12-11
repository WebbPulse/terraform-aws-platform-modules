variables {
  name = "example-placeholder"
}

run "the_zip_is_built_from_the_on_disk_package_with_run_sh_executable" {
  command = plan

  assert {
    condition     = endswith(output.source_dir, "/lambda/placeholder/package") && output.output_file_mode == "0755"
    error_message = "The placeholder must be zipped from the on-disk package with mode 0755; inline content sources drop the execute bit run.sh needs."
  }

  assert {
    condition     = endswith(output.output_path, "/.build/example-placeholder.zip")
    error_message = "The zip must be written under .build with the caller's name, so two callers never share a file."
  }

  assert {
    condition     = length(output.output_base64sha256) == 44
    error_message = "The zip must carry a base64 SHA-256 for source_code_hash."
  }
}

run "run_sh_starts_the_placeholder_server" {
  command = plan

  assert {
    condition     = strcontains(file("${path.module}/lambda/placeholder/package/run.sh"), "lambda_api_placeholder.py") && fileexists("${path.module}/lambda/placeholder/package/lambda_api_placeholder.py")
    error_message = "run.sh, the Web Adapter handler, must exec the placeholder server shipped beside it."
  }
}

run "a_name_with_a_path_separator_is_refused" {
  command = plan

  variables {
    name = "../escape"
  }

  expect_failures = [var.name]
}
