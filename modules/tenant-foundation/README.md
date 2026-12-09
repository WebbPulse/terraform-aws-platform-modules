# terraform-aws-tenant-foundation

The Terraform half of the shared multi-tenant interface (Standupless document "Shared multi-tenant
interface (PLAT-241)"), for one product and environment.

It carries the pooled tenant key and its KEK store (Tyler's pooled-key decision on PLAT-241,
2026-12-09):

- exactly one symmetric KMS customer-managed key per product and environment,
  `alias/<product>-<environment>/tenant`, with automatic rotation off (rotate on demand only), a
  30-day deletion window and `prevent_destroy`;
- a key-store table, `<product>-<environment>-tenant-keys`, on demand, holding each org's
  key-encryption key (KEK) at `pk = <org_id>#KEK`, `sk = <version>`: 32 random bytes wrapped by the
  pooled key under encryption context `org_id` and `product`. It has point-in-time recovery with a
  7-day window, deletion protection on, no backups, and the tag `webbpulse:backup = never`, so
  deleting an org's items crypto-shreds that org once the window ages out, inside the public "within
  30 days" erasure commitment;
- a key-service policy for the roles that create, unwrap and shred KEKs:
  `kms:GenerateDataKeyWithoutPlaintext` and `kms:Decrypt` on that one key under
  `kms:EncryptionContext:product = <product>` with an `org_id`, `kms:RotateKeyOnDemand` on it, and
  `PutItem`, `GetItem`, `Query` and `DeleteItem` on the key store. It never grants key creation,
  aliases or key deletion.

And the Stripe billing webhook endpoint:

- a standard-tier SSM SecureString under the AWS managed `aws/ssm` key for the webhook signing
  secret, named `/<product>/<environment>/stripe/webhook-signing-secret` by default. Terraform seeds
  a placeholder once and ignores the value from then on; the real `whsec_` value is put out of band
  from 1Password;
- a managed policy granting `ssm:GetParameter` on that one parameter, attached to every role in
  `service_role_names`;
- the URL to register as the product's Stripe webhook endpoint, `api_base_url` plus the shared route
  `/billing/stripe/webhook`.

The tenant-access role and the metering schedules land here in later releases (PLAT-244).

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation`.

## Usage

```hcl
module "tenant_foundation" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation"
  version = "~> 2.57"

  product     = "flag"
  environment = "staging"

  service_role_names     = [module.api.role_name]
  key_service_role_names = [module.api.role_name]
  api_base_url           = "https://api.staging.example.com"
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
| `key_service_role_names` | Role names the key-service policy is attached to, by position | `[]` |
| `service_role_names` | Role names the reader policy is attached to, by position | `[]` |
| `api_base_url` | https base URL of the API serving `POST /billing/stripe/webhook`, no trailing slash | `null` |
| `stripe_webhook_secret_parameter_name` | Overrides the parameter name | `null` |
| `tags` | Tags on every resource | `{}` |

## Outputs

| Name | Description |
| --- | --- |
| `pooled_key_arn` | ARN of the pooled tenant key |
| `pooled_key_id` | Key ID of the pooled tenant key |
| `pooled_key_alias_name` | Alias of the pooled tenant key |
| `key_store_table_name` | Name of the key-store table |
| `key_store_table_arn` | ARN of the key-store table |
| `key_service_policy_arn` | ARN of the key-service policy |
| `key_service_policy_json` | The key-service policy document |
| `stripe_webhook_secret_parameter_name` | Name of the signing secret parameter |
| `stripe_webhook_secret_parameter_arn` | ARN of the signing secret parameter |
| `stripe_webhook_url` | URL to register with Stripe, or null without `api_base_url` |
| `stripe_webhook_policy_arn` | ARN of the reader policy |
| `stripe_webhook_policy_json` | The reader policy document |

## Gotchas

- With an S3 Bucket Key, S3 sends the bucket ARN to KMS as context, never `org_id`, so SSE-KMS alone
  cannot shred one org. Anything that must be shreddable is envelope-encrypted client-side under the
  org's KEK before `PutObject`.
- Deleting the pooled key or the key-store table shreds every org of the product at once. The key
  carries `prevent_destroy` and the table deletion protection; never add the table to an AWS Backup
  plan or take on-demand backups, because a copy outlives the shred.
- Stripe webhook endpoints are not managed here. Register `stripe_webhook_url` in the Stripe
  dashboard (test mode for staging, live for production), one endpoint per product per environment.
- The parameter's value is ignored after the create, so `terraform apply` never reverts a rotated
  secret, and a replaced parameter (a renamed one) comes back holding the placeholder until the
  secret is put again.
- Reading the parameter with `WithDecryption` needs no KMS grant: the `aws/ssm` key policy allows
  any principal in the account through SSM.
