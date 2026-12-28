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

- the name of the SSM SecureString the webhook signing secret lives in,
  `/<product>/<environment>/stripe/webhook-signing-secret` by default. Since 2.83.0 the module does
  not create it: the consumer creates it and puts the `whsec_` value in it out of band from
  1Password, so the secret never enters Terraform state or a plan;
- a managed policy granting `ssm:GetParameter` on that one parameter, attached to every role in
  `service_role_names`;
- the URL to register as the product's Stripe webhook endpoint, `api_base_url` plus the shared route
  `/billing/stripe/webhook`.

A product with no Stripe webhook, or one whose signing secret lives elsewhere, sets
`stripe_webhook_enabled = false` and gets only the pooled key pieces: no reader policy, and every `stripe_webhook_*` output is null.

And, only when `tenant_access_role` is set, the tenant-access role, `<product>-<environment>-tenant-access`.
Its trust policy admits the named roles only, and only with the session tag `org_id` (26 characters)
and no other tag. Every grant is confined to that org:

- items of `table_arns` and their indexes whose partition key starts `<org_id>#`, through
  `dynamodb:LeadingKeys`, and read only on the key store. There is no `Scan`;
- objects under `<org_prefix><org_id>/` in each bucket, and listing of that prefix;
- `kms:Decrypt` on the pooled key under encryption context `org_id = <org_id>` and
  `product = <product>`;
- for buckets marked `pooled_key_encrypted`, S3's own use of the pooled key, bound to
  `kms:ViaService` and the bucket ARN.

Metering schedules are not part of the module: each product schedules its own reporter Lambdas.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation`.

## Usage

```hcl
module "tenant_foundation" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/tenant-foundation"
  version = "~> 2.109"

  product     = "flag"
  environment = "staging"

  service_role_names     = [module.api.role_name]
  key_service_role_names = [module.api.role_name]
  api_base_url           = "https://api.staging.example.com"

  tenant_access_role = {
    trusted_role_names = [module.api.role_name]
    table_arns         = [module.dynamodb.table_arns["flags"]]
    buckets = {
      snapshots = {
        bucket_arn = module.snapshots_bucket.bucket_arn
        org_prefix = "snapshots/v1/"
      }
    }
  }
}
```

Then create the parameter holding the signing secret Stripe shows for the endpoint. Run it again
with the rolled value to rotate:

```sh
op read "op://<Vault>/Stripe webhook staging/password" |
  aws ssm put-parameter --name /flag/staging/stripe/webhook-signing-secret \
    --type SecureString --tier Standard --key-id alias/aws/ssm --overwrite \
    --value file:///dev/stdin
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `product` | Short product key, 2 to 24 lowercase letters and digits, no hyphen | required |
| `environment` | Environment key, 2 to 16 lowercase letters and digits, no hyphen | required |
| `key_service_role_names` | Role names the key-service policy is attached to, by position | `[]` |
| `service_role_names` | Role names the reader policy is attached to, by position; must be empty when the webhook is off | `[]` |
| `api_base_url` | https base URL of the API serving `POST /billing/stripe/webhook`, no trailing slash | `null` |
| `stripe_webhook_secret_parameter_name` | Overrides the parameter name; must be null when the webhook is off | `null` |
| `stripe_webhook_enabled` | Creates the reader policy for the signing secret and its attachments; the parameter is the consumer's | `true` |
| `tenant_access_role` | Creates the tenant-access role: `trusted_role_names`, `table_arns`, `buckets` (`bucket_arn`, `org_prefix` defaulting to `orgs/`, `pooled_key_encrypted`) and `read_only` | `null` |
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
| `tenant_access_role_arn` | ARN of the tenant-access role, or null without one |
| `tenant_access_role_name` | Name of the tenant-access role, or null without one |
| `stripe_webhook_secret_parameter_name` | Name of the signing secret parameter, or null when the webhook is off |
| `stripe_webhook_secret_parameter_arn` | ARN of the signing secret parameter, or null when the webhook is off |
| `stripe_webhook_url` | URL to register with Stripe, or null without `api_base_url` or when the webhook is off |
| `stripe_webhook_policy_arn` | ARN of the reader policy, or null when the webhook is off |
| `stripe_webhook_policy_json` | The reader policy document, or null when the webhook is off |

## Gotchas

- Naming a role in `trusted_role_names` is the whole grant: in one account IAM needs no matching
  `sts:AssumeRole` policy on the caller. Name a CI role on staging only.
- List only tables whose partition key and every index partition key lead with `<org_id>#`. The role
  is denied every item of a table keyed another way.
- S3 answers 403, not 404, when the role reads an object of its own org that does not exist, because
  its `s3:ListBucket` holds only for a prefix listing. Do not read that 403 as a broken fence.
- With an S3 Bucket Key, S3 sends the bucket ARN to KMS as context, never `org_id`, so SSE-KMS alone
  cannot shred one org. Anything that must be shreddable is envelope-encrypted client-side under the
  org's KEK before `PutObject`.
- Deleting the pooled key or the key-store table shreds every org of the product at once. The key
  carries `prevent_destroy` and the table deletion protection; never add the table to an AWS Backup
  plan or take on-demand backups, because a copy outlives the shred.
- Stripe webhook endpoints are not managed here. Register `stripe_webhook_url` in the Stripe
  dashboard (test mode for staging, live for production), one endpoint per product per environment.
- Since 2.83.0 the module no longer manages the parameter. Its own `removed` block with
  `destroy = false` makes the upgrade forget the parameter without deleting it, so the live secret
  keeps working. Earlier releases seeded a placeholder through Terraform, so old state versions in
  the backend still hold it, and a stack that ever wrote the real value through Terraform holds that
  too: roll the webhook secret in Stripe, put the new value with the command above, and purge the
  old state versions.
- Since 2.82.0 the reader policy sits at `[0]`. The module's own `moved` block carries existing
  state there, so the upgrade plans a move and no change.
- Reading the parameter with `WithDecryption` needs no KMS grant: the `aws/ssm` key policy allows
  any principal in the account through SSM.
