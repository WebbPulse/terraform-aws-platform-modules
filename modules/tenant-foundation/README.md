# terraform-aws-tenant-foundation

The Terraform half of the shared multi-tenant interface (Standupless document "Shared multi-tenant
interface (PLAT-241)"), for one product and environment.

Today it carries the Stripe billing webhook endpoint only:

- a standard-tier SSM SecureString under the AWS managed `aws/ssm` key for the webhook signing
  secret, named `/<product>/<environment>/stripe/webhook-signing-secret` by default. Terraform seeds
  a placeholder once and ignores the value from then on; the real `whsec_` value is put out of band
  from 1Password;
- a managed policy granting `ssm:GetParameter` on that one parameter, attached to every role in
  `service_role_names`;
- the URL to register as the product's Stripe webhook endpoint, `api_base_url` plus the shared route
  `/billing/stripe/webhook`.

The pooled tenant KMS key and its per-org KEK store, the tenant-access role and the metering schedules
land here in later releases (PLAT-244).

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation`.

## Usage

```hcl
module "tenant_foundation" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation"
  version = "~> 2.57"

  product     = "flag"
  environment = "staging"

  service_role_names = [module.api.role_name]
  api_base_url       = "https://api.staging.example.com"
}
```

Then put the signing secret Stripe shows for the endpoint:

```sh
op read "op://<Vault>/Stripe webhook staging/password" |
  aws ssm put-parameter --name /flag/staging/stripe/webhook-signing-secret \
    --type SecureString --overwrite --value file:///dev/stdin
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `product` | Short product key, 2 to 24 lowercase letters and digits, no hyphen | required |
| `environment` | Environment key, 2 to 16 lowercase letters and digits, no hyphen | required |
| `service_role_names` | Role names the reader policy is attached to, by position | `[]` |
| `api_base_url` | https base URL of the API serving `POST /billing/stripe/webhook`, no trailing slash | `null` |
| `stripe_webhook_secret_parameter_name` | Overrides the parameter name | `null` |
| `tags` | Tags on every resource | `{}` |

## Outputs

| Name | Description |
| --- | --- |
| `stripe_webhook_secret_parameter_name` | Name of the signing secret parameter |
| `stripe_webhook_secret_parameter_arn` | ARN of the signing secret parameter |
| `stripe_webhook_url` | URL to register with Stripe, or null without `api_base_url` |
| `stripe_webhook_policy_arn` | ARN of the reader policy |
| `stripe_webhook_policy_json` | The reader policy document |

## Gotchas

- Stripe webhook endpoints are not managed here. Register `stripe_webhook_url` in the Stripe
  dashboard (test mode for staging, live for production), one endpoint per product per environment.
- The parameter's value is ignored after the create, so `terraform apply` never reverts a rotated
  secret, and a replaced parameter (a renamed one) comes back holding the placeholder until the
  secret is put again.
- Reading the parameter with `WithDecryption` needs no KMS grant: the `aws/ssm` key policy allows
  any principal in the account through SSM.
