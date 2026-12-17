# terraform-aws-stripe-billing

A product's Stripe account as code, for one product and environment: products, prices (flat,
tiered graduated or volume, and metered), billing meters, the customer portal
configuration and manual tax rates. Each billing product has its own Stripe account in the
WebbPulse organization, test mode for staging and live mode for production.

It pairs with `tenant-foundation` (PLAT-244), which names the SSM parameter for the webhook signing
secret and the `stripe_webhook_url` the endpoint is registered against. Since 2.83.0 this module
manages no webhook endpoint: the Stripe provider keeps an endpoint's signing secret in Terraform
state, so the endpoint is registered in the dashboard and its secret goes into SSM out of band. See
"Webhook endpoint" below.

It uses Stripe's own provider, [`stripe/stripe`](https://registry.terraform.io/providers/stripe/stripe)
pinned at `0.4.0` (decision on PLAT-403, 2026-12-10). The community `lukasaron/stripe` provider is
archived.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/stripe-billing`.

## Usage

```hcl
ephemeral "aws_ssm_parameter" "stripe_terraform_key" {
  arn             = "arn:aws:ssm:us-west-2:111122223333:parameter/flag/stripe/terraform-api-key"
  with_decryption = true
}

provider "stripe" {
  api_key = ephemeral.aws_ssm_parameter.stripe_terraform_key.value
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
    plan_switching = {
      enabled             = true
      products            = ["pro"]
      allowed_updates     = ["price"]
      adjustable_quantity = { enabled = false }
    }
  }
}
```

`examples/stripe-billing-basic` is the same wiring end to end.

### Gating an environment

Gate the module with `count` on the call, so production stays off until its Stripe account is
activated and its key is in SSM. The module has no `enabled` input of its own:

```hcl
variable "stripe_billing_enabled" {
  description = "Whether this environment manages its Stripe account; false until the account is activated."
  type        = bool
  default     = false
}

ephemeral "aws_ssm_parameter" "stripe_terraform_key" {
  count = var.stripe_billing_enabled ? 1 : 0

  arn             = "arn:aws:ssm:us-west-2:111122223333:parameter/flag/stripe/terraform-api-key"
  with_decryption = true
}

provider "stripe" {
  api_key = one(ephemeral.aws_ssm_parameter.stripe_terraform_key[*].value)
}

module "stripe_billing" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/stripe-billing"
  version = "~> 2.86"
  count   = var.stripe_billing_enabled ? 1 : 0

  # ...
}
```

When billing is off the run reads no parameter and declares no Stripe objects, so a missing
parameter cannot fail the plan. Read outputs through `one(module.stripe_billing[*].price_ids)` so
they are null while billing is off. Spanwake's `infra/stripe.tf` is a working example.

### Portal quantities

`portal.plan_switching.allowed_updates` decides what a customer may change when switching plans,
and `portal.plan_switching.adjustable_quantity` decides whether they may change each listed
product's quantity in the portal, between an optional `minimum` and `maximum`. It applies to every
product in `plan_switching.products` and defaults to `{ enabled = false }`, because a per-seat
quantity syncs from the app's membership, not from the portal. `minimum` defaults to 1 whether or
not quantities are enabled, because Stripe stores `minimum = 1` on every plan-switching product;
before 2.91.0 the module sent `null`, and adding a product to plan switching failed the apply with
an inconsistent-result error on `adjustable_quantity.minimum`. Before 2.86.0 the module sent no
`adjustable_quantity`, so a portal imported with it enabled kept it; upgrading turns it off unless
the call sets `adjustable_quantity = { enabled = true }`.

## Keys

Two restricted keys per product per environment, never one shared secret key, and never the
account's standard secret key:

| Key | Mode | Used by | Lives in |
| --- | --- | --- | --- |
| Terraform key | test for staging, live for production | the `stripe` provider | the product's 1Password vault, then an SSM SecureString at `/<product>/stripe/terraform-api-key` in the environment's account, read with `ephemeral "aws_ssm_parameter"` |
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
  aws ssm put-parameter --name /<product>/stripe/terraform-api-key --type SecureString \
    --overwrite --value file:///dev/stdin
```

The Terraform key goes into an SSM SecureString encrypted with the default `aws/ssm` key, and the
provider reads it through `ephemeral "aws_ssm_parameter"`, as the usage above shows. That is the one
supported path, because it is the only one a control-plane speculative PR plan can read with no
Platform change: the plan role's `ReadOnlyAccess` includes `ssm:GetParameter` and the `aws/ssm`
decrypt, and an ephemeral value never lands in state or a plan file. The alternatives:

- A sensitive workspace variable works, but puts the key in the state of whoever sets the
  variable (Platform's, when WebbPulse-Platform manages the workspace's variables).
- A Secrets Manager secret fails a speculative plan: `ReadOnlyAccess` has no
  `secretsmanager:GetSecretValue`, and the plane only reads the secrets listed in the workspace's
  `plan_secret_arns` (`webbpulse_plan_secret_names` in WebbPulse-Platform). Use it only after
  adding the secret there.

For the runtime key, the same `op read` pipes into
`aws secretsmanager put-secret-value --secret-id <id> --secret-string file:///dev/stdin`, where
`<id>` is the product's `app` secret, whose `STRIPE_API_KEY` field is operator-owned (see
`app-secrets`). Never paste a key into a terminal, a ticket or a chat.

`stripe_account_id` names the account the key belongs to. With a per-account restricted key the
key already decides the account. With an organization key, also set the provider's
`stripe_account` to that id. `live_mode` guards the other axis: every managed object's
postcondition fails an apply whose key is in the other mode.

## Webhook endpoint

Stripe returns an endpoint's signing secret only in the create response, and the stripe provider
keeps it in Terraform state from then on, where anyone who can read state could forge events. So
since 2.83.0 the module manages no endpoint and writes no secret:

1. Register tenant-foundation's `stripe_webhook_url` in the product account's dashboard (test mode
   for staging, live for production), subscribed to `checkout.session.completed`,
   `customer.subscription.created`, `customer.subscription.updated`,
   `customer.subscription.deleted` and `invoice.payment_failed`, with the API version the app pins.
2. Store the signing secret in the product's 1Password vault and put it into the parameter
   tenant-foundation's `stripe_webhook_secret_parameter_name` names, as the tenant-foundation
   README shows.

Upgrading from 2.82.0 or earlier, the module's own `removed` blocks forget the endpoint and the
parameter without deleting either, so webhooks keep arriving. The old secret is still in old state
versions: roll it in the dashboard, put the new value into SSM, and purge the old state versions.
The webhook inputs are accepted, ignored and warned about by a check for one release.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `product` | Product key, as in tenant-foundation | required |
| `environment` | Environment key, as in tenant-foundation | required |
| `stripe_account_id` | The product's Stripe account id, `acct_...` | required |
| `live_mode` | Whether the provider's key is live; false for staging | `false` |
| `stripe_webhook_url`, `stripe_webhook_secret_parameter_name`, `write_webhook_secret`, `webhook_events`, `webhook_api_version` | Deprecated and ignored since 2.83.0 | `null` |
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
| `webhook_endpoint_id`, `webhook_secret_parameter_name` | Deprecated, always null since 2.83.0 |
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
  meter deactivates it. Stripe keeps archived objects
  forever, so a product key, once used, should not be reused for something else.
- A meter's `event_name` is unique per account among active meters; renaming a meter key replaces
  the meter, and the old one must deactivate before the new one with the same event name creates.
  Change the event name in the same step, or apply twice.
- Test and live mode are separate object sets in one account. Staging and production keep separate
  state and separate ids; never share a `price_ids` value across environments.
- Importing objects set up by hand (Standupless, STUP-35) is the adopting product's follow-up:
  add `import` blocks keyed by the module's map keys.
