variables {
  name_prefix            = "example-staging"
  point_in_time_recovery = true

  tables = {
    keys = {
      attributes              = [{ name = "id", type = "S" }]
      hash_key                = "id"
      recovery_period_in_days = 7
    }

    sessions = {
      attributes = [{ name = "id", type = "S" }]
      hash_key   = "id"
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

mock_provider "aws" {
  alias = "mock"
}

run "per_table_period_reaches_the_resource" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.this["keys"].point_in_time_recovery[0].recovery_period_in_days == 7
    error_message = "A table's own recovery_period_in_days must reach the point_in_time_recovery block unchanged."
  }

  assert {
    condition     = aws_dynamodb_table.this["keys"].point_in_time_recovery[0].enabled
    error_message = "Setting a recovery period must not turn point-in-time recovery off."
  }
}

run "out_of_range_period_is_rejected" {
  command = plan

  variables {
    tables = {
      keys = {
        attributes              = [{ name = "id", type = "S" }]
        hash_key                = "id"
        recovery_period_in_days = 36
      }
    }
  }

  expect_failures = [var.tables]
}

run "zero_period_is_rejected" {
  command = plan

  variables {
    tables = {
      keys = {
        attributes              = [{ name = "id", type = "S" }]
        hash_key                = "id"
        recovery_period_in_days = 0
      }
    }
  }

  expect_failures = [var.tables]
}

run "fractional_period_is_rejected" {
  command = plan

  variables {
    tables = {
      keys = {
        attributes              = [{ name = "id", type = "S" }]
        hash_key                = "id"
        recovery_period_in_days = 7.5
      }
    }
  }

  expect_failures = [var.tables]
}

run "period_with_pitr_off_is_rejected" {
  command = plan

  variables {
    point_in_time_recovery = false

    tables = {
      keys = {
        attributes              = [{ name = "id", type = "S" }]
        hash_key                = "id"
        recovery_period_in_days = 7
      }
    }
  }

  expect_failures = [var.tables]
}

run "per_table_pitr_on_allows_period_under_module_wide_off" {
  command = plan

  variables {
    point_in_time_recovery = false

    tables = {
      keys = {
        attributes              = [{ name = "id", type = "S" }]
        hash_key                = "id"
        point_in_time_recovery  = true
        recovery_period_in_days = 7
      }
    }
  }

  assert {
    condition     = aws_dynamodb_table.this["keys"].point_in_time_recovery[0].recovery_period_in_days == 7
    error_message = "A table that turns PITR on itself may set a period even when the module-wide default is off."
  }
}

run "null_period_is_left_to_the_provider" {
  command = apply

  providers = {
    aws = aws.mock
  }

  assert {
    condition     = aws_dynamodb_table.this["sessions"].point_in_time_recovery[0].enabled
    error_message = "A table with no period of its own must still take the module-wide point_in_time_recovery."
  }

  assert {
    condition     = aws_dynamodb_table.this["sessions"].point_in_time_recovery[0].recovery_period_in_days == 0
    error_message = "A table with no period of its own must leave recovery_period_in_days unset so the provider default applies; the mock fills an unset computed number with 0."
  }

  assert {
    condition     = aws_dynamodb_table.this["keys"].point_in_time_recovery[0].recovery_period_in_days == 7
    error_message = "A table's own period must still reach the resource under the mock provider."
  }
}
