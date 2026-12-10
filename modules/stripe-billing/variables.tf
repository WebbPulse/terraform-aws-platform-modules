variable "product" {
  description = "Short product key, for example \"stup\" or \"flag\", matching the tenant-foundation product. It goes into the description of the webhook endpoint and the portal configuration, and into the managed_by metadata on every Stripe object. Lowercase letters and digits only."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,23}$", var.product))
    error_message = "product must be 2 to 24 lowercase letters and digits, starting with a letter, with no hyphen."
  }
}

variable "environment" {
  description = "Environment key, for example \"staging\" or \"prod\", matching the tenant-foundation environment. The provider's key decides test or live mode; this only labels the objects."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,15}$", var.environment))
    error_message = "environment must be 2 to 16 lowercase letters and digits, starting with a letter, with no hyphen."
  }
}

variable "stripe_account_id" {
  description = "The product's own Stripe account in the WebbPulse organization, for example \"acct_1UkxmoI383NKypyv\" for Flagvane. The provider's key decides which account Terraform writes to; this id labels every object's metadata, is exported, and is what the caller passes as the provider's stripe_account when it authenticates with an organization key."
  type        = string

  validation {
    condition     = can(regex("^acct_[A-Za-z0-9]{8,32}$", var.stripe_account_id))
    error_message = "stripe_account_id must be a Stripe account id such as acct_1UkxmoI383NKypyv."
  }
}

variable "live_mode" {
  description = "Whether the provider's key is a live-mode key. False for staging (a test-mode key), true for production. The webhook endpoint fails its postcondition when the mode Stripe reports differs, so a live key cannot slip into staging or a test key into production."
  type        = bool
  default     = false
}

variable "stripe_webhook_url" {
  description = "URL the Stripe webhook endpoint posts to. Pass tenant-foundation's stripe_webhook_url output, so the route stays the shared /billing/stripe/webhook."
  type        = string

  validation {
    condition     = can(regex("^https://[^\\s/]+(/[^\\s]*)?$", var.stripe_webhook_url))
    error_message = "stripe_webhook_url must be an https URL. Pass tenant-foundation's stripe_webhook_url output, which is null until its api_base_url is set."
  }
}

variable "stripe_webhook_secret_parameter_name" {
  description = "Name of the SSM SecureString that holds the webhook signing secret. Pass tenant-foundation's stripe_webhook_secret_parameter_name output; tenant-foundation creates the parameter and this module only writes its value."
  type        = string

  validation {
    condition     = can(regex("^/[A-Za-z0-9_./-]{1,1000}[A-Za-z0-9_.-]$", var.stripe_webhook_secret_parameter_name))
    error_message = "stripe_webhook_secret_parameter_name must be a hierarchical SSM name starting with /, not ending with /."
  }
}

variable "write_webhook_secret" {
  description = "Whether to write the signing secret Stripe returns when it creates the webhook endpoint into stripe_webhook_secret_parameter_name. Stripe returns the secret only at creation, so set false for an endpoint adopted with an import block and put its secret out of band instead."
  type        = bool
  default     = true
}

variable "webhook_events" {
  description = "Event types the webhook endpoint subscribes to. The default is exactly what webbpulse.integrations.stripe handles: checkout completion, the subscription lifecycle and failed invoice payments."
  type        = list(string)
  default = [
    "checkout.session.completed",
    "customer.subscription.created",
    "customer.subscription.updated",
    "customer.subscription.deleted",
    "invoice.payment_failed",
  ]

  validation {
    condition     = length(var.webhook_events) > 0 && length(var.webhook_events) == length(distinct(var.webhook_events))
    error_message = "webhook_events must list at least one event type, each once."
  }

  validation {
    condition     = alltrue([for event in var.webhook_events : can(regex("^[a-z_]+(\\.[a-z_]+)+$", event))])
    error_message = "Each webhook_events entry must be a concrete Stripe event type such as \"invoice.paid\". The \"*\" wildcard is refused: the handler would receive events it does not expect."
  }
}

variable "webhook_api_version" {
  description = "Stripe API version events are rendered in for this endpoint, for example \"2026-11-17.clover\". Set it to the STRIPE_API_VERSION the app pins. Null uses the account's default version. Changing it replaces the endpoint, which issues a new signing secret."
  type        = string
  default     = null

  validation {
    condition     = var.webhook_api_version == null || can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(\\.[a-z]+)?$", coalesce(var.webhook_api_version, "2000-01-01")))
    error_message = "webhook_api_version must look like 2026-11-17 or 2026-11-17.clover, or be null."
  }
}

variable "products" {
  description = <<-EOT
    Stripe products, keyed by a stable module key such as "pro" that prices refer to. The key is
    also written to the product's metadata as module_key, so the app and an import can find it.

    - name: shown to customers on Checkout, invoices and the portal.
    - description, url, unit_label, tax_code: as Stripe defines them. tax_code is a Stripe Tax
      code such as "txcd_10103001" (SaaS for business use); null uses the account's default.
    - statement_descriptor: 5 to 22 characters, shown on card statements in place of the account
      default for this product.
    - marketing_features: up to 15 lines shown on pricing tables.
    - active: false archives the product without deleting it.
  EOT
  type = map(object({
    name                 = string
    description          = optional(string)
    active               = optional(bool, true)
    tax_code             = optional(string)
    unit_label           = optional(string)
    statement_descriptor = optional(string)
    url                  = optional(string)
    marketing_features   = optional(list(string), [])
    metadata             = optional(map(string), {})
  }))
  default = {}

  validation {
    condition     = alltrue([for key in keys(var.products) : can(regex("^[a-z][a-z0-9_-]{0,62}$", key))])
    error_message = "products keys must be 1 to 63 lowercase letters, digits, hyphens and underscores, starting with a letter."
  }

  validation {
    condition     = alltrue([for product in values(var.products) : length(trimspace(product.name)) > 0])
    error_message = "Every product needs a non-empty name."
  }

  validation {
    condition     = alltrue([for product in values(var.products) : product.statement_descriptor == null || can(regex("^[^<>\\\\'\"*]{5,22}$", coalesce(product.statement_descriptor, "xxxxx")))])
    error_message = "statement_descriptor must be 5 to 22 characters without < > \\ ' \" or *."
  }

  validation {
    condition     = alltrue([for product in values(var.products) : product.tax_code == null || can(regex("^txcd_[0-9]{8}$", coalesce(product.tax_code, "txcd_00000000")))])
    error_message = "tax_code must be a Stripe Tax code such as txcd_10103001, or null."
  }

  validation {
    condition     = alltrue([for product in values(var.products) : length(product.marketing_features) <= 15 && alltrue([for feature in product.marketing_features : length(feature) > 0 && length(feature) <= 80])])
    error_message = "A product takes at most 15 marketing_features, each 1 to 80 characters."
  }
}

variable "meters" {
  description = <<-EOT
    Billing meters, keyed by a stable module key that metered prices refer to.

    - display_name: the meter's name in the dashboard and on invoices.
    - event_name: the event_name the app sends meter events under; unique per account.
    - aggregation: "sum" of the values, "count" of the events, or the "last" value in the period.
    - customer_payload_key: the payload key holding the Stripe customer id.
    - value_payload_key: the payload key holding the numeric value.
    - event_time_window: "day" or "hour" when the app sends pre-aggregated events, else null.
  EOT
  type = map(object({
    display_name         = string
    event_name           = string
    aggregation          = optional(string, "sum")
    customer_payload_key = optional(string, "stripe_customer_id")
    value_payload_key    = optional(string, "value")
    event_time_window    = optional(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for key in keys(var.meters) : can(regex("^[a-z][a-z0-9_-]{0,62}$", key))])
    error_message = "meters keys must be 1 to 63 lowercase letters, digits, hyphens and underscores, starting with a letter."
  }

  validation {
    condition     = alltrue([for meter in values(var.meters) : can(regex("^[A-Za-z0-9_.:-]{1,100}$", meter.event_name))])
    error_message = "A meter event_name must be 1 to 100 letters, digits, underscores, dots, colons and hyphens."
  }

  validation {
    condition     = length(distinct([for meter in values(var.meters) : meter.event_name])) == length(var.meters)
    error_message = "Each meter needs its own event_name: Stripe allows one active meter per event name."
  }

  validation {
    condition     = alltrue([for meter in values(var.meters) : contains(["sum", "count", "last"], meter.aggregation)])
    error_message = "A meter aggregation must be sum, count or last."
  }

  validation {
    condition     = alltrue([for meter in values(var.meters) : meter.event_time_window == null || contains(["day", "hour"], coalesce(meter.event_time_window, "day"))])
    error_message = "A meter event_time_window must be day, hour or null."
  }
}

variable "prices" {
  description = <<-EOT
    Stripe prices, keyed by a stable module key. Each prices exactly one way:

    - flat: unit_amount (an integer in the currency's minor unit, 0 for free) or
      unit_amount_decimal (up to 12 decimal places) charged per unit;
    - tiered: tiers plus tiers_mode, "graduated" (each unit priced by the tier it falls in) or
      "volume" (every unit priced by the tier the total reaches). Every tier but the last takes an
      ascending integer up_to; the last takes "inf". A tier needs unit_amount, unit_amount_decimal
      or flat_amount.

    product is a key of products. recurring is null for a one-time price; otherwise interval is
    day, week, month or year. recurring.meter, a key of meters, makes the price metered: usage
    reported to that meter is billed at the end of each period. transform_quantity divides usage
    before pricing (for example per 1000 calls) and cannot be combined with tiers.

    lookup_key is how the app finds the price (webbpulse.integrations.stripe find_price_id); it is
    unique across the map, and moves to the replacement when a price is replaced. Stripe prices are
    immutable: changing an amount, a tier, the currency or recurring replaces the price, and the
    old one is archived. tax_behavior, once inclusive or exclusive, cannot change either.
  EOT
  type = map(object({
    product             = string
    currency            = optional(string, "usd")
    nickname            = optional(string)
    lookup_key          = optional(string)
    active              = optional(bool, true)
    tax_behavior        = optional(string)
    unit_amount         = optional(number)
    unit_amount_decimal = optional(string)
    tiers_mode          = optional(string)
    tiers = optional(list(object({
      up_to               = string
      unit_amount         = optional(number)
      unit_amount_decimal = optional(string)
      flat_amount         = optional(number)
    })), [])
    recurring = optional(object({
      interval          = string
      interval_count    = optional(number, 1)
      meter             = optional(string)
      trial_period_days = optional(number)
    }))
    transform_quantity = optional(object({
      divide_by = number
      round     = string
    }))
    metadata = optional(map(string), {})
  }))
  default = {}

  validation {
    condition     = alltrue([for key in keys(var.prices) : can(regex("^[a-z][a-z0-9_-]{0,62}$", key))])
    error_message = "prices keys must be 1 to 63 lowercase letters, digits, hyphens and underscores, starting with a letter."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : contains(keys(var.products), price.product)])
    error_message = "Every price's product must be a key of products."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : can(regex("^[a-z]{3}$", price.currency))])
    error_message = "A price currency must be a three-letter lowercase ISO code such as usd."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : (price.unit_amount != null ? 1 : 0) + (price.unit_amount_decimal != null ? 1 : 0) + (length(price.tiers) > 0 ? 1 : 0) == 1])
    error_message = "Each price sets exactly one of unit_amount, unit_amount_decimal or tiers."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.unit_amount == null || try(price.unit_amount >= 0 && floor(price.unit_amount) == price.unit_amount, false)])
    error_message = "unit_amount must be a non-negative integer in the currency's minor unit, for example 1500 for $15.00."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.unit_amount_decimal == null || can(regex("^[0-9]+(\\.[0-9]{1,12})?$", coalesce(price.unit_amount_decimal, "0")))])
    error_message = "unit_amount_decimal must be a non-negative decimal string with at most 12 decimal places."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : (length(price.tiers) > 0) == (price.tiers_mode != null)])
    error_message = "tiers and tiers_mode go together: a tiered price needs both, a flat price neither."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.tiers_mode == null || contains(["graduated", "volume"], coalesce(price.tiers_mode, "graduated"))])
    error_message = "tiers_mode must be graduated or volume."
  }

  validation {
    condition = alltrue([for price in values(var.prices) : length(price.tiers) == 0 || (
      price.tiers[length(price.tiers) - 1].up_to == "inf" &&
      alltrue([for tier in slice(price.tiers, 0, length(price.tiers) - 1) : can(regex("^[1-9][0-9]*$", tier.up_to))]) &&
      alltrue([for index in range(max(0, length(price.tiers) - 2)) : try(tonumber(price.tiers[index].up_to) < tonumber(price.tiers[index + 1].up_to), false)])
    )])
    error_message = "Tiers must have ascending positive integer up_to values and end with a tier whose up_to is \"inf\"."
  }

  validation {
    condition     = alltrue(flatten([for price in values(var.prices) : [for tier in price.tiers : tier.unit_amount != null || tier.unit_amount_decimal != null || tier.flat_amount != null]]))
    error_message = "Every tier needs unit_amount, unit_amount_decimal or flat_amount."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.recurring == null || contains(["day", "week", "month", "year"], try(price.recurring.interval, ""))])
    error_message = "recurring.interval must be day, week, month or year."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.recurring == null || try(price.recurring.interval_count >= 1 && floor(price.recurring.interval_count) == price.recurring.interval_count, false)])
    error_message = "recurring.interval_count must be a positive integer."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : try(price.recurring.meter, null) == null || contains(keys(var.meters), try(price.recurring.meter, ""))])
    error_message = "recurring.meter must be a key of meters."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : try(price.recurring.meter, null) == null || try(price.recurring.trial_period_days, null) == null])
    error_message = "A metered price cannot take trial_period_days; put the trial on the subscription."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.transform_quantity == null || length(price.tiers) == 0])
    error_message = "transform_quantity cannot be combined with tiers."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.transform_quantity == null || try(price.transform_quantity.divide_by >= 1 && floor(price.transform_quantity.divide_by) == price.transform_quantity.divide_by && contains(["up", "down"], price.transform_quantity.round), false)])
    error_message = "transform_quantity.divide_by must be a positive integer and round must be up or down."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.tax_behavior == null || contains(["inclusive", "exclusive", "unspecified"], coalesce(price.tax_behavior, "unspecified"))])
    error_message = "tax_behavior must be inclusive, exclusive, unspecified or null."
  }

  validation {
    condition     = alltrue([for price in values(var.prices) : price.lookup_key == null || can(regex("^[A-Za-z0-9_.:-]{1,200}$", coalesce(price.lookup_key, "x")))])
    error_message = "A lookup_key must be 1 to 200 letters, digits, underscores, dots, colons and hyphens."
  }

  validation {
    condition     = length(compact([for price in values(var.prices) : price.lookup_key])) == length(distinct(compact([for price in values(var.prices) : price.lookup_key])))
    error_message = "Each lookup_key may name only one price."
  }
}

variable "portal" {
  description = <<-EOT
    The customer portal configuration, or null to manage none. Customers reach it through the
    portal sessions the app creates; pass the output portal_configuration_id as the session's
    configuration, because the account's default configuration stays dashboard-managed.

    - headline, privacy_policy_url, terms_of_service_url: the portal's business profile.
    - default_return_url: where "return" goes when a session sets no return_url.
    - customer_update_fields: what customers may edit, from email, address, shipping, phone and
      tax_id. Empty turns the feature off.
    - invoice_history, payment_method_update: on or off.
    - cancel: whether customers may cancel, at_period_end or immediately, with proration_behavior
      none or create_prorations, and the cancellation reasons offered (empty asks none).
    - plan_switching: whether customers may switch between the listed products' prices; each
      product key offers every active recurring price of that product. Up to 10 products.
    - login_page: whether Stripe hosts a shareable portal login page.
  EOT
  type = object({
    headline               = optional(string)
    privacy_policy_url     = optional(string)
    terms_of_service_url   = optional(string)
    default_return_url     = optional(string)
    customer_update_fields = optional(list(string), ["email", "address", "tax_id"])
    invoice_history        = optional(bool, true)
    payment_method_update  = optional(bool, true)
    cancel = optional(object({
      enabled              = optional(bool, true)
      mode                 = optional(string, "at_period_end")
      proration_behavior   = optional(string, "none")
      cancellation_reasons = optional(list(string), [])
    }), {})
    plan_switching = optional(object({
      enabled            = optional(bool, false)
      products           = optional(list(string), [])
      allowed_updates    = optional(list(string), ["price"])
      proration_behavior = optional(string, "create_prorations")
    }), {})
    login_page = optional(bool, false)
  })
  default = null

  validation {
    condition     = var.portal == null || alltrue([for url in compact([try(var.portal.privacy_policy_url, null), try(var.portal.terms_of_service_url, null), try(var.portal.default_return_url, null)]) : can(regex("^https://[^\\s]+$", url))])
    error_message = "The portal URLs must be https URLs."
  }

  validation {
    condition     = var.portal == null || length(setsubtract(try(var.portal.customer_update_fields, []), ["email", "address", "shipping", "phone", "tax_id"])) == 0
    error_message = "portal.customer_update_fields may only list email, address, shipping, phone and tax_id."
  }

  validation {
    condition     = var.portal == null || (contains(["at_period_end", "immediately"], try(var.portal.cancel.mode, "")) && contains(["none", "create_prorations"], try(var.portal.cancel.proration_behavior, "")))
    error_message = "portal.cancel.mode must be at_period_end or immediately, and its proration_behavior none or create_prorations."
  }

  validation {
    condition     = var.portal == null || length(setsubtract(try(var.portal.cancel.cancellation_reasons, []), ["customer_service", "low_quality", "missing_features", "other", "switched_service", "too_complex", "too_expensive", "unused"])) == 0
    error_message = "portal.cancel.cancellation_reasons must be Stripe's reasons: customer_service, low_quality, missing_features, other, switched_service, too_complex, too_expensive, unused."
  }

  validation {
    condition     = var.portal == null || alltrue([for key in try(var.portal.plan_switching.products, []) : contains(keys(var.products), key)])
    error_message = "portal.plan_switching.products must be keys of products."
  }

  validation {
    condition     = var.portal == null || !try(var.portal.plan_switching.enabled, false) || (length(try(var.portal.plan_switching.products, [])) >= 1 && length(try(var.portal.plan_switching.products, [])) <= 10)
    error_message = "Plan switching needs 1 to 10 products."
  }

  validation {
    condition     = var.portal == null || (length(setsubtract(try(var.portal.plan_switching.allowed_updates, []), ["price", "quantity", "promotion_code"])) == 0 && contains(["none", "create_prorations", "always_invoice"], try(var.portal.plan_switching.proration_behavior, "")))
    error_message = "portal.plan_switching.allowed_updates may list price, quantity and promotion_code, and its proration_behavior must be none, create_prorations or always_invoice."
  }
}

variable "tax_rates" {
  description = <<-EOT
    Manual tax rates, keyed by a stable module key, for products that charge a fixed rate instead
    of Stripe Tax. Stripe Tax registrations and the account's tax settings stay dashboard-only.

    - display_name: shown on invoices and receipts, for example "VAT" or "Sales tax".
    - percentage: 0 to 100.
    - inclusive: whether prices already include the tax.
    - country (ISO 3166-1 alpha-2), state (ISO 3166-2 without the country), jurisdiction,
      tax_type (such as vat or sales_tax) and description: as Stripe defines them.
    Stripe tax rates are immutable in percentage and inclusive; changing either replaces the rate.
  EOT
  type = map(object({
    display_name = string
    percentage   = number
    inclusive    = bool
    active       = optional(bool, true)
    country      = optional(string)
    state        = optional(string)
    jurisdiction = optional(string)
    tax_type     = optional(string)
    description  = optional(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for key in keys(var.tax_rates) : can(regex("^[a-z][a-z0-9_-]{0,62}$", key))])
    error_message = "tax_rates keys must be 1 to 63 lowercase letters, digits, hyphens and underscores, starting with a letter."
  }

  validation {
    condition     = alltrue([for rate in values(var.tax_rates) : rate.percentage >= 0 && rate.percentage <= 100])
    error_message = "A tax rate percentage must be between 0 and 100."
  }

  validation {
    condition     = alltrue([for rate in values(var.tax_rates) : rate.country == null || can(regex("^[A-Z]{2}$", coalesce(rate.country, "US")))])
    error_message = "A tax rate country must be a two-letter uppercase ISO 3166-1 code."
  }

  validation {
    condition     = alltrue([for rate in values(var.tax_rates) : rate.tax_type == null || contains(["amusement_tax", "communications_tax", "gst", "hst", "igst", "jct", "lease_tax", "pst", "qst", "retail_delivery_fee", "rst", "sales_tax", "service_tax", "vat"], coalesce(rate.tax_type, "vat"))])
    error_message = "A tax rate tax_type must be one of Stripe's tax types, such as vat or sales_tax."
  }
}

variable "metadata" {
  description = "Metadata added to every Stripe object the module creates, under the module's own managed_by, product and environment keys, which win on a clash."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for key, value in var.metadata : length(key) <= 40 && length(value) <= 500])
    error_message = "Stripe metadata keys are at most 40 characters and values at most 500."
  }
}
