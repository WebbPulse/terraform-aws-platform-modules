resource "stripe_billing_portal_configuration" "this" {
  count = var.portal == null ? 0 : 1

  name               = "${local.name_prefix} customer portal"
  active             = true
  default_return_url = var.portal.default_return_url
  metadata           = local.metadata

  business_profile = {
    headline             = var.portal.headline
    privacy_policy_url   = var.portal.privacy_policy_url
    terms_of_service_url = var.portal.terms_of_service_url
  }

  login_page = {
    enabled = var.portal.login_page
  }

  features = {
    customer_update = {
      enabled         = length(var.portal.customer_update_fields) > 0
      allowed_updates = var.portal.customer_update_fields
    }

    invoice_history = {
      enabled = var.portal.invoice_history
    }

    payment_method_update = {
      enabled = var.portal.payment_method_update
    }

    subscription_cancel = {
      enabled            = var.portal.cancel.enabled
      mode               = var.portal.cancel.mode
      proration_behavior = var.portal.cancel.proration_behavior
      cancellation_reason = length(var.portal.cancel.cancellation_reasons) == 0 ? null : {
        enabled = true
        options = var.portal.cancel.cancellation_reasons
      }
    }

    subscription_update = {
      enabled                 = var.portal.plan_switching.enabled
      default_allowed_updates = var.portal.plan_switching.enabled ? var.portal.plan_switching.allowed_updates : null
      proration_behavior      = var.portal.plan_switching.enabled ? var.portal.plan_switching.proration_behavior : null
      products                = var.portal.plan_switching.enabled ? local.plan_switching_products : null
    }
  }

  lifecycle {
    postcondition {
      condition     = self.livemode == var.live_mode
      error_message = "The provider's Stripe key is in the wrong mode for live_mode: staging takes a test-mode key and production a live-mode key."
    }
  }
}
