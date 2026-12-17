output "stripe_account_id" {
  description = "The Stripe account this module manages, as passed in."
  value       = var.stripe_account_id
}

output "product_ids" {
  description = "Stripe product ids, by products key."
  value       = { for key, product in stripe_product.this : key => product.id }
}

output "price_ids" {
  description = "Stripe price ids, by prices key. A price replaced by an amount change gets a new id; apps should prefer price_lookup_keys."
  value       = { for key, price in stripe_price.this : key => price.id }
}

output "price_lookup_keys" {
  description = "Lookup keys, by prices key, for the prices that set one. The app resolves these with find_price_id, so they survive a price replacement."
  value       = { for key, price in var.prices : key => price.lookup_key if price.lookup_key != null }
}

output "meter_ids" {
  description = "Stripe billing meter ids, by meters key."
  value       = { for key, meter in stripe_billing_meter.this : key => meter.id }
}

output "meter_event_names" {
  description = "The event_name the app sends meter events under, by meters key."
  value       = { for key, meter in var.meters : key => meter.event_name }
}

output "webhook_endpoint_id" {
  description = "Deprecated: always null since 2.83.0, when the module stopped managing the webhook endpoint so its signing secret stays out of Terraform state. Removed in a later release."
  value       = null
}

output "webhook_secret_parameter_name" {
  description = "Deprecated: always null since 2.83.0, when the module stopped writing the webhook signing secret. Read the name from tenant-foundation's stripe_webhook_secret_parameter_name. Removed in a later release."
  value       = null
}

output "portal_configuration_id" {
  description = "Id of the customer portal configuration to pass as configuration when creating portal sessions, or null when portal is null."
  value       = one(stripe_billing_portal_configuration.this[*].id)
}

output "tax_rate_ids" {
  description = "Stripe tax rate ids, by tax_rates key."
  value       = { for key, rate in stripe_tax_rate.this : key => rate.id }
}
