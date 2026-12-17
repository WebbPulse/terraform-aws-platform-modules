locals {
  name_prefix = "${var.product}-${var.environment}"

  metadata = merge(var.metadata, {
    managed_by            = "terraform"
    webbpulse_product     = var.product
    webbpulse_environment = var.environment
  })

  plan_switching_products = var.portal == null ? [] : [
    for product_key in var.portal.plan_switching.products : {
      product             = stripe_product.this[product_key].id
      adjustable_quantity = var.portal.plan_switching.adjustable_quantity
      prices = [
        for price_key in sort(keys(var.prices)) : stripe_price.this[price_key].id
        if var.prices[price_key].product == product_key && var.prices[price_key].active && var.prices[price_key].recurring != null
      ]
    }
  ]
}
