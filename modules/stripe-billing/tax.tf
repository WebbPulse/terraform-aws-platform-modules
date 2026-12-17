resource "stripe_tax_rate" "this" {
  for_each = var.tax_rates

  display_name = each.value.display_name
  percentage   = each.value.percentage
  inclusive    = each.value.inclusive
  active       = each.value.active
  country      = each.value.country
  state        = each.value.state
  jurisdiction = each.value.jurisdiction
  tax_type     = each.value.tax_type
  description  = each.value.description
  metadata     = merge(local.metadata, { module_key = each.key })

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }
  }
}
