resource "stripe_product" "this" {
  for_each = var.products

  name                 = each.value.name
  description          = each.value.description
  active               = each.value.active
  tax_code             = each.value.tax_code
  unit_label           = each.value.unit_label
  statement_descriptor = each.value.statement_descriptor
  url                  = each.value.url
  type                 = "service"
  metadata             = merge(each.value.metadata, local.metadata, { module_key = each.key })

  dynamic "marketing_features" {
    for_each = each.value.marketing_features

    content {
      name = marketing_features.value
    }
  }

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }
  }
}

resource "stripe_billing_meter" "this" {
  for_each = var.meters

  display_name      = each.value.display_name
  event_name        = each.value.event_name
  event_time_window = each.value.event_time_window

  customer_mapping {
    type              = "by_id"
    event_payload_key = each.value.customer_payload_key
  }

  default_aggregation {
    formula = each.value.aggregation
  }

  dynamic "value_settings" {
    for_each = each.value.aggregation == "count" ? [] : [each.value.value_payload_key]

    content {
      event_payload_key = value_settings.value
    }
  }

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }
  }
}

resource "stripe_price" "this" {
  for_each = var.prices

  product             = stripe_product.this[each.value.product].id
  currency            = each.value.currency
  nickname            = each.value.nickname
  lookup_key          = each.value.lookup_key
  transfer_lookup_key = each.value.lookup_key == null ? null : true
  active              = each.value.active
  tax_behavior        = each.value.tax_behavior
  billing_scheme      = length(each.value.tiers) > 0 ? "tiered" : "per_unit"
  unit_amount         = each.value.unit_amount
  unit_amount_decimal = each.value.unit_amount_decimal
  tiers_mode          = each.value.tiers_mode
  metadata            = merge(each.value.metadata, local.metadata, { module_key = each.key })

  transform_quantity = each.value.transform_quantity == null ? null : {
    divide_by = each.value.transform_quantity.divide_by
    round     = each.value.transform_quantity.round
  }

  dynamic "tiers" {
    for_each = each.value.tiers

    content {
      up_to               = tiers.value.up_to
      unit_amount         = tiers.value.unit_amount
      unit_amount_decimal = tiers.value.unit_amount_decimal
      flat_amount         = tiers.value.flat_amount
    }
  }

  dynamic "recurring" {
    for_each = each.value.recurring == null ? [] : [each.value.recurring]

    content {
      interval          = recurring.value.interval
      interval_count    = recurring.value.interval_count
      trial_period_days = recurring.value.trial_period_days
      usage_type        = recurring.value.meter == null ? "licensed" : "metered"
      meter             = recurring.value.meter == null ? null : stripe_billing_meter.this[recurring.value.meter].id
    }
  }

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }

    create_before_destroy = true
  }
}
