# terraform-aws-stripe-billing

A product's Stripe account as code, for one product and environment: products, prices (flat,
tiered graduated or volume, and metered), billing meters, the webhook endpoint, the customer portal
configuration and manual tax rates. Each billing product has its own Stripe account in the
WebbPulse organization, test mode for staging and live mode for production.

It pairs with `tenant-foundation` (PLAT-244), which owns the SSM parameter for the webhook signing
secret and the `stripe_webhook_url` the endpoint is registered against. This module takes both as
inputs and creates neither: it registers the endpoint at that URL and writes the signing secret
Stripe returns into that parameter, write-only, so the secret never shows in a plan, an output or
the parameter's state.

It uses Stripe's own provider, [`stripe/stripe`](https://registry.terraform.io/providers/stripe/stripe)
pinned at `0.4.0` (decision on PLAT-403, 2026-12-10). The community `lukasaron/stripe` provider is
archived.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/stripe-billing`.

## Usage

```hcl
provider "stripe" {
  api_key = var.stripe_api_key
}

module "tenant_foundation" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation"
  version = "~> 2.60"

  product      = "flag"
  environment  = "staging"
  api_base_url = "https://api.staging.example.com"
}

module "stripe_billing" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/stripe-billing"
  version = "~> 2.60"

  product           = "flag"
  environment       = "staging"
  stripe_account_id = "acct_1UkxmoI383NKypyv"
  live_mode         = false

  stripe_webhook_url                   = module.tenant_foundation.stripe_webhook_url
  stripe_webhook_secret_parameter_name = module.tenant_foundation.stripe_webhook_secret_parameter_name

  products = {
    pro = { name = "Flagvane Pro", tax_code = "txcd_10103001" }
  }

  meters = {
    evaluations = { display_name = "Flag evaluations", event_name = "flag_evaluations" }
  }

  prices = {
    pro_monthly = {
      product     = "pro"
      unit_amount = 1500
      lookup_key  = "pro_monthly"
      recurring   = { interval = "month" }
    }
    pro_seats = {
      product    = "pro"
      tiers_mode = "graduated"
      tiers      = [{ up_to = "5", unit_amount = 0 }, { up_to = "inf", unit_amount = 800 }]
      recurring  = { interval = "month" }
    }
    evaluations = {
      product             = "pro"
      unit_amount_decimal = "0.05"
      lookup_key          = "evaluations"
      recurring           = { interval = "month", meter = "evaluations" }
    }
  }

  portal = {
    headline           = "Manage your Flagvane subscription"
    default_return_url = "https://app.staging.example.com/settings/billing"
  }
}
```

`examples/stripe-billing-basic` is the same wiring end to end.

## Keys

Two restricted keys per product per environment, never one shared secret key, and never the
account's standard secret key:

| Key | Mode | Used by | Lives in |
| --- | --- | --- | --- |
| Terraform key | test for staging, live for production | the `stripe` provider | the product's 1Password vault, then the workspace's sensitive `stripe_api_key` variable or a Secrets Manager secret the run reads |
| Runtime key | same as the environment | `webbpulse.integrations.stripe` in the app | the product's 1Password vault, then `STRIPE_API_KEY` in the product's `app` secret |

The Terraform key is a restricted key with write access to Products, Prices, Billing meters,
Webhook endpoints, Customer portal and Tax rates, and nothing else. The runtime key is a separate
restricted key scoped to what the app calls: Prices read, Customers write, Checkout Sessions write,
Customer portal write, Subscriptions write, and Billing meter events write for a metered product.
Rotating one never touches the other.

Create each key in the product account's dashboard, store it in the product's 1Password vault (for
example `Flagvane`, item `Stripe staging Terraform key`), and move it on through stdin so it is
never echoed, never in shell history and never in the repo:

```sh
op read 'op://<Vault>/<Item>/credential' |
  aws secretsmanager put-secret-value --secret-id <id> --secret-string file:///dev/stdin
```

For the runtime key, `<id>` is the product's `app` secret, whose `STRIPE_API_KEY` field is
operator-owned (see `app-secrets`). For the Terraform key, put it in the workspace's sensitive
variable the same way through the control plane's variable API, or in a Secrets Manager secret the
run reads with an ephemeral resource. Never paste a key into a terminal, a ticket or a chat.

`stripe_account_id` names the account the key belongs to. With a per-account restricted key the
key already decides the account. With an organization key, also set the provider's
`stripe_account` to that id. `live_mode` guards the other axis: the webhook endpoint's
postcondition fails an apply whose key is in the other mode.

## Webhook signing secret

Stripe returns an endpoint's signing secret only in the create response. The module writes it into
`stripe_webhook_secret_parameter_name` with `overwrite`, as a write-only `value_wo` whose version
follows the endpoint id, so:

- a new endpoint, or one replaced because `webhook_api_version` changed, rewrites the parameter;
- a URL or event list change updates the endpoint in place and keeps the secret;
- the secret is in the stripe provider's state as a sensitive attribute and nowhere else Terraform
  keeps.

tenant-foundation still owns the parameter: it creates it, sets its description and tags and
ignores its value. This module ignores description and tags and only writes the value, so the two
never drift each other. To adopt an endpoint made by hand, import it with an `import` block, set
`write_webhook_secret = false`, and put its secret out of band as the tenant-foundation README
shows.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `product` | Product key, as in tenant-foundation | required |
| `environment` | Environment key, as in tenant-foundation | required |
| `stripe_account_id` | The product's Stripe account id, `acct_...` | required |
| `live_mode` | Whether the provider's key is live; false for staging | `false` |
| `stripe_webhook_url` | tenant-foundation's `stripe_webhook_url` | required |
| `stripe_webhook_secret_parameter_name` | tenant-foundation's `stripe_webhook_secret_parameter_name` | required |
| `write_webhook_secret` | Write the signing secret into the parameter | `true` |
| `webhook_events` | Event types the endpoint receives; no wildcard | the five `webbpulse.integrations.stripe` handles |
| `webhook_api_version` | API version events are rendered in | `null` |
| `products` | Map of products: name, description, tax code, unit label, statement descriptor, URL, marketing features | `{}` |
| `meters` | Map of billing meters: display name, event name, aggregation, payload keys, time window | `{}` |
| `prices` | Map of prices: flat, tiered or metered, recurring or one-time, lookup key, tax behavior | `{}` |
| `portal` | Customer portal configuration, or null for none | `null` |
| `tax_rates` | Map of manual tax rates | `{}` |
| `metadata` | Metadata on every Stripe object | `{}` |

## Outputs

| Name | Description |
| --- | --- |
| `stripe_account_id` | The account, as passed in |
| `product_ids` | Product ids by key |
| `price_ids` | Price ids by key |
| `price_lookup_keys` | Lookup keys by price key, for the prices that set one |
| `meter_ids` | Meter ids by key |
| `meter_event_names` | Meter event names by key |
| `webhook_endpoint_id` | Webhook endpoint id |
| `webhook_secret_parameter_name` | Parameter the signing secret was written to, or null |
| `portal_configuration_id` | Portal configuration id, or null |
| `tax_rate_ids` | Tax rate ids by key |

## Dashboard-only

The provider and the Stripe API leave these to the dashboard of each product account. Each is a
one-time setup per account and mode, recorded on the adopting product's ticket:

- account activation (business details, bank account, identity verification) and the account name;
- public business name, support email, phone and URL, and the account's default statement
  descriptor and its shortened form;
- branding: icon, logo, brand and accent colors for Checkout, invoices, receipts and the portal;
- Stripe Tax settings (origin address, default tax code and tax behavior) and tax registrations.
  The provider has `stripe_tax_registration`, but a registration is a filing commitment in a
  jurisdiction, so it stays a deliberate dashboard step;
- the account's default customer portal configuration. This module creates a named one; the app
  passes `portal_configuration_id` when it creates a portal session;
- creating and rotating the restricted keys themselves;
- emails to customers (receipts, failed payment and renewal reminders), Smart Retries and dunning
  settings under Billing settings;
- payment method enablement, which `stripe_payment_method_configuration` could cover later if a
  product needs a non-default set.

## Gotchas

- Prices are immutable. Changing an amount, a tier, the currency, `recurring` or
  `transform_quantity` replaces the price. The replacement is created first and takes the lookup
  key atomically (`transfer_lookup_key`), then the old price is archived, never deleted.
  Subscriptions on the old price keep it until migrated. Apps resolve prices by `lookup_key`, so
  they follow the replacement without a deploy.
- `tax_behavior`, once `inclusive` or `exclusive`, cannot change, and changing it replaces the
  price.
- Destroying a product, a price, a tax rate or the portal configuration archives it; destroying a
  meter deactivates it; destroying the webhook endpoint deletes it. Stripe keeps archived objects
  forever, so a product key, once used, should not be reused for something else.
- A meter's `event_name` is unique per account among active meters; renaming a meter key replaces
  the meter, and the old one must deactivate before the new one with the same event name creates.
  Change the event name in the same step, or apply twice.
- Test and live mode are separate object sets in one account. Staging and production keep separate
  state and separate ids; never share a `price_ids` value across environments.
- The webhook endpoint must be reachable at `stripe_webhook_url` before Stripe sends events to it,
  but creating it needs no reachability: Stripe only starts delivering.
- Importing objects set up by hand (Standupless, STUP-35) is the adopting product's follow-up:
  add `import` blocks keyed by the module's map keys.
