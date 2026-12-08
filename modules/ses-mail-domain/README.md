# terraform-aws-ses-mail-domain

One domain's mail DNS for SES v2: a domain identity with Easy DKIM, a custom MAIL FROM subdomain
with its MX and SPF, an apex SPF that can carry other senders through a transition, DMARC, and an
apex MX to SES inbound held behind a cutover flag.

It is built for a zone the SES account does not own. The identity is created through the default
`aws` provider, which fixes the SES region, and every record is written through `aws.records`.
`record_mode` decides how much of the DNS the module writes:

| `record_mode` | Writes | Hands to the zone owner in `external_records` |
| --- | --- | --- |
| `all` | every record | nothing |
| `dkim_only` | the three `<token>._domainkey.<domain>` CNAMEs | MAIL FROM MX and TXT, apex TXT, DMARC, apex MX once enabled |
| `none` | nothing | everything, the DKIM CNAMEs included |

`dkim_only` is the shape for a zone whose owner manages the apex MX and TXT itself and grants the
mail account a writer role limited to CNAMEs on `*._domainkey.<domain>`. Every record is also
published as its own structured output whatever the mode, so the zone owner can read the exact
value from the mail root's state and keep it as data.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/ses-mail-domain`.

## Usage

A zone the caller owns outright:

```hcl
module "mail_domain" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/ses-mail-domain"
  version = "~> 2.46"

  providers = {
    aws         = aws
    aws.records = aws
  }

  domain  = "example.com"
  zone_id = aws_route53_zone.example.zone_id

  spf_includes    = ["_spf.google.com"]
  apex_mx_enabled = false
}
```

A zone in another account, written through a DKIM-only writer role:

```hcl
provider "aws" {
  alias  = "dkim_writer"
  region = "us-west-2"

  assume_role {
    role_arn = var.dkim_writer_role_arn
  }
}

module "mail_domain" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/ses-mail-domain"
  version = "~> 2.46"

  providers = {
    aws         = aws
    aws.records = aws.dkim_writer
  }

  domain      = "example.com"
  zone_id     = var.zone_id
  record_mode = "dkim_only"
}

output "zone_owner_records" {
  value = module.mail_domain.external_records
}
```

The zone owner then writes each entry of `external_records` with `for_each`, using its `name`,
`type`, `ttl` and `records` as given.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `domain` | Domain verified with Easy DKIM, and the apex the records describe | required |
| `zone_id` | Hosted zone the records are written into through `aws.records`; required unless `record_mode` is `none` | `null` |
| `record_mode` | `all`, `dkim_only` or `none` | `"all"` |
| `mail_from_subdomain` | Label of the MAIL FROM subdomain under `domain` | `"mail"` |
| `behavior_on_mx_failure` | `USE_DEFAULT_VALUE` or `REJECT_MESSAGE` | `"USE_DEFAULT_VALUE"` |
| `dkim_signing_key_length` | `RSA_1024_BIT` or `RSA_2048_BIT` | `"RSA_2048_BIT"` |
| `configuration_set_name` | Existing configuration set attached to the identity; null attaches none | `null` |
| `spf_includes` | Extra apex SPF includes next to `amazonses.com`, bare domains | `[]` |
| `apex_txt_values` | Other apex TXT values kept in the same record set as the SPF | `[]` |
| `dmarc_policy` | `none`, `quarantine` or `reject` | `"none"` |
| `dmarc_rua_addresses` | Aggregate report addresses; null means `dmarc@<domain>` | `null` |
| `apex_mx_enabled` | Publish the apex MX to `inbound-smtp.<region>.amazonaws.com` | `false` |
| `record_ttl` | TTL on every record | `300` |
| `allow_overwrite` | Take over a record set that already exists | `false` |
| `tags` | Tags on the domain identity | `{}` |

## Outputs

Every record output is an object of `name`, `type`, `ttl` and `records`.

| Name | Description |
| --- | --- |
| `identity_arn` | ARN of the domain identity |
| `identity_name` | The verified domain |
| `verified_for_sending` | SES verification status as of the last refresh |
| `dkim_status` | Easy DKIM status as of the last refresh, `SUCCESS` once the CNAMEs resolve |
| `dkim_tokens` | The three Easy DKIM tokens |
| `mail_from_domain` | `<mail_from_subdomain>.<domain>` |
| `apex_mx_target` | `inbound-smtp.<region>.amazonaws.com` |
| `apex_spf_value` | The apex SPF string |
| `dmarc_value` | The DMARC TXT value |
| `dkim_records` | The DKIM CNAMEs keyed `dkim_0` to `dkim_2` |
| `mail_from_mx_record` | MX at the MAIL FROM domain to `feedback-smtp.<region>.amazonses.com` |
| `mail_from_spf_record` | SPF TXT at the MAIL FROM domain |
| `apex_txt_record` | Apex TXT set: the SPF string, then `apex_txt_values` |
| `dmarc_record` | TXT at `_dmarc.<domain>` |
| `apex_mx_record` | Apex MX to SES inbound, published whether or not `apex_mx_enabled` is set |
| `external_records` | Every record the module did not write, keyed by purpose |
| `written_record_fqdns` | FQDNs of the records the module wrote |

## Gotchas

- **`aws.records` is always required**, even in `none` mode, because a module cannot take a
  provider alias conditionally. A caller that owns its zone passes its default provider twice. For
  the same reason the module cannot `terraform validate` standalone, and CI validates it through
  its examples instead.
- The region in the MAIL FROM MX and the apex MX comes from the default `aws` provider, the one SES
  lives behind, not from `aws.records`. A writer role in another region does not move them.
- **Route 53 keeps every TXT value at a name in one record set.** In `all` mode the module owns the
  apex TXT set, so any other apex TXT value (site verification, another SPF-less token) must be
  passed in `apex_txt_values` or it is deleted. In `dkim_only` mode the zone owner merges
  `apex_txt_record` into its own data instead. There must only ever be one `v=spf1` value; the
  module refuses one in `apex_txt_values`.
- **Turning on `apex_mx_enabled` is the inbound cutover.** The apex MX set then holds only
  `10 inbound-smtp.<region>.amazonaws.com`, so mail stops reaching any previous provider. Stage the
  rest first with the flag off, confirm DKIM shows `SUCCESS`, then flip it.
- `dkim_status` and `verified_for_sending` are read on refresh. SES checks the CNAMEs on its own
  schedule, so the first apply usually reports `PENDING` and a later plan or refresh shows
  `SUCCESS`. Nothing in the module waits for verification.
- `allow_overwrite` defaults to false so adopting a zone that already has an apex TXT or MX fails
  loudly. Set it, or import the record sets into
  `module.<name>.aws_route53_record.zone_owner["apex_txt"]` and friends, when taking one over.
- This module is not `ses-identity`. It owns no configuration set, event destination or recipient
  identities; attach an existing set with `configuration_set_name`. A domain must not be managed by
  both modules, since both create the same SES identity.
