variables {
  name_prefix = "example-staging"

  tables = {
    events = {
      attributes = [
        { name = "pk", type = "S" },
        { name = "sk", type = "S" },
        { name = "actor", type = "S" },
        { name = "occurred_at", type = "N" },
        { name = "tenant", type = "S" },
      ]
      hash_key  = "pk"
      range_key = "sk"

      global_secondary_indexes = [
        {
          name      = "by_tenant"
          hash_key  = "tenant"
          range_key = "occurred_at"
        },
        {
          name               = "by_actor"
          hash_key           = "actor"
          projection_type    = "INCLUDE"
          non_key_attributes = ["tenant", "occurred_at"]
        },
      ]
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

run "tables_output_lists_every_index" {
  command = plan

  assert {
    condition     = [for index in output.tables["events"].global_secondary_indexes : index.name] == ["by_actor", "by_tenant"]
    error_message = "global_secondary_indexes must list every index on the table, sorted by name."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[1].hash_key == "tenant"
    error_message = "An index with a sort key must report its hash_key from the planned key_schema."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[1].range_key == "occurred_at"
    error_message = "An index with a sort key must report its range_key from the planned key_schema."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[1].projection_type == "ALL"
    error_message = "An index that sets no projection_type must report the module default, ALL."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[1].non_key_attributes == null
    error_message = "An index without an INCLUDE projection must report null non_key_attributes."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[0].hash_key == "actor"
    error_message = "An index without a sort key must still report its hash_key."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[0].range_key == null
    error_message = "An index without a sort key must report a null range_key."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[0].projection_type == "INCLUDE"
    error_message = "An INCLUDE index must report its projection_type."
  }

  assert {
    condition     = output.tables["events"].global_secondary_indexes[0].non_key_attributes == tolist(["occurred_at", "tenant"])
    error_message = "An INCLUDE index must report its non_key_attributes as a sorted list."
  }

  assert {
    condition     = length(output.tables["sessions"].global_secondary_indexes) == 0
    error_message = "A table without indexes must report an empty list, not null."
  }
}
