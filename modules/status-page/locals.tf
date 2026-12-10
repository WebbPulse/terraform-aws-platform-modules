locals {
  aliases = var.domain == null ? [] : [var.domain]

  ordered_component_keys = [
    for sort_key in sort([
      for key, component in var.components : format("%06d/%s", component.position, key)
    ]) : split("/", sort_key)[1]
  ]

  handler_components = [
    for key in local.ordered_component_keys : {
      key         = key
      name        = var.components[key].name
      description = var.components[key].description
      alarm_arns  = var.components[key].alarm_arns
    }
  ]

  is_image = var.generator.package_type == "Image"

  function_name = "${var.name}-generator"

  table_key = "incidents"

  incidents_table = {
    attributes = [
      { name = "pk", type = "S" },
      { name = "sk", type = "S" },
      { name = "gsi1pk", type = "S" },
      { name = "gsi1sk", type = "S" },
    ]
    hash_key  = "pk"
    range_key = "sk"
    global_secondary_indexes = [
      { name = "gsi1", hash_key = "gsi1pk", range_key = "gsi1sk" },
    ]
    ttl_attribute = "expires_at"
  }

  handler_environment = {
    STATUS_PAGE_NAME                  = var.name
    STATUS_PAGE_TITLE                 = var.title
    STATUS_PAGE_URL                   = module.frontend.frontend_url
    STATUS_PAGE_BUCKET                = module.frontend.bucket_name
    STATUS_PAGE_DISTRIBUTION_ID       = module.frontend.distribution_id
    STATUS_PAGE_INVALIDATE_ON_CHANGE  = tostring(var.invalidate_on_change)
    STATUS_PAGE_CACHE_MAX_AGE_SECONDS = tostring(var.cache_max_age_seconds)
    STATUS_PAGE_TABLE_NAME            = module.incidents.table_names[local.table_key]
    STATUS_PAGE_HISTORY_DAYS          = tostring(var.history_days)
    STATUS_PAGE_COMPONENTS            = jsonencode(local.handler_components)
  }

  refresh_input = jsonencode({ status_page = "refresh" })
}
