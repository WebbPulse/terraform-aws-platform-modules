locals {
  table_names = {
    for key, table in var.tables : key => var.name_prefix == "" ? key : "${var.name_prefix}-${key}"
  }

  table_tags = {
    for key, table in var.tables : key => merge(
      var.name_tag ? { Name = local.table_names[key] } : {},
      var.tags,
      table.tags,
    )
  }

  stream_view_type = {
    for key, table in var.tables : key => (
      table.stream_view_type != null ? table.stream_view_type :
      var.stream_enabled ? var.stream_view_type : null
    )
  }

  stream_enabled = {
    for key, table in var.tables : key => local.stream_view_type[key] != null
  }
}

locals {
  global_secondary_indexes = {
    for key, table in var.tables : key => [
      for name in sort([for gsi in table.global_secondary_indexes : gsi.name]) : one([
        for gsi in table.global_secondary_indexes : {
          name               = gsi.name
          hash_key           = gsi.hash_key
          range_key          = gsi.range_key
          projection_type    = gsi.projection_type
          non_key_attributes = gsi.non_key_attributes == null ? null : sort(gsi.non_key_attributes)
          read_capacity      = gsi.read_capacity
          write_capacity     = gsi.write_capacity
        } if gsi.name == name
      ])
    ]
  }
}
