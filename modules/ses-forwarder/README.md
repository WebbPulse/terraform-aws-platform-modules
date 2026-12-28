# terraform-aws-ses-forwarder

Forwards mail that SES receives to external mailboxes such as Gmail. An SES receipt rule writes
each raw message to S3 and then invokes this function, which:

1. drops the message, logging it and sending nothing, when SES's `spamVerdict`, `virusVerdict` or
   `dmarcVerdict` is `FAIL`, except that a spam `FAIL` alone is excused when DMARC passes and the
   single From address is on a domain in `trusted_sender_domains`;
2. maps each receipt recipient to its destinations through a routing document in SSM;
3. reads the raw message from S3 and rewrites its headers so the forward passes SPF and DMARC;
4. sends it with SES v2 `SendEmail` raw content, through an optional configuration set.

The module ships the Lambda source (`lambda/forwarder/forwarder.py`, Python 3.13, arm64, no
dependency beyond the boto3 in the runtime) and creates the function, its log group, a least
privilege role, the routing parameter and the permission letting SES invoke it. It does not create
the receipt rule, the rule set, the bucket or the SES identity.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/ses-forwarder`.

## Usage

```hcl
module "mail_forwarder" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/ses-forwarder"
  version = "~> 2.46"

  name               = "webbpulse-mail"
  mail_bucket_name   = aws_s3_bucket.inbound.bucket
  mail_object_prefix = "inbound/"

  from_address = "forwarder@webbpulse.com"
  from_label   = "webbpulse"

  default_destinations = [var.personal_inbox]
  routes = {
    "tyler@webbpulse.com" = [var.personal_inbox]
  }

  receipt_rule_arn = "arn:aws:ses:us-west-2:${local.account_id}:receipt-rule-set/inbound:receipt-rule/webbpulse-com"
}

resource "aws_ses_receipt_rule" "webbpulse" {
  name          = "webbpulse-com"
  rule_set_name = "inbound"
  recipients    = ["webbpulse.com"]
  enabled       = true
  scan_enabled  = true

  s3_action {
    position          = 1
    bucket_name       = aws_s3_bucket.inbound.bucket
    object_key_prefix = "inbound/"
  }

  lambda_action {
    position        = 2
    function_arn    = module.mail_forwarder.function_arn
    invocation_type = "Event"
  }

  depends_on = [module.mail_forwarder]
}
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Prefix for the function, role, log group and routing parameter | required |
| `mail_bucket_name` | Bucket the receipt rule's S3 action writes to | required |
| `mail_object_prefix` | The S3 action's `object_key_prefix`; `s3:GetObject` is granted on `<prefix>*` only | `""` |
| `mail_bucket_kms_key_arn` | KMS key the S3 action encrypts with; grants `kms:Decrypt` on it | `null` |
| `from_address` | Verified address every forward is sent from, for example `forwarder@webbpulse.com` | required |
| `from_label` | Label in the forwarded From, as in `"Jane Doe via <label>"` | required |
| `sending_identity` | SES identity (domain or address) `ses:SendRawEmail` is granted on; null is the domain of `from_address` | `null` |
| `default_destinations` | Seed for the routing default, normally the personal Gmail; empty drops unmatched mail | required |
| `routes` | Seed for the routes: address or `@domain` to a list of destinations | `{}` |
| `routes_parameter_name` | SSM parameter holding the routing document; null is `/<name>/forwarder/routes` | `null` |
| `routes_cache_seconds` | How long a warm function reuses the routing document, 0 to 3600 | `60` |
| `configuration_set_name` | Configuration set every forward is sent through, also granted on the role | `null` |
| `additional_send_resource_arns` | Further SES resources the role may send against, for sandbox recipient identities | `[]` |
| `max_message_bytes` | Largest rewritten message forwarded whole; a larger one becomes a notice. At most 40 MiB | `41943040` |
| `trusted_sender_domains` | From domains, and their subdomains, whose spam `FAIL` is excused when DMARC passes. Virus and DMARC failures always drop | `[]` |
| `store_only_addresses` | Lowercase addresses kept in the bucket and never forwarded, whatever the routing document says; plus-addressed variants included | `[]` |
| `receipt_rule_arn` | Narrows the SES invoke permission to one receipt rule; null allows any rule in the account | `null` |
| `memory_size` | Function memory in MB | `512` |
| `timeout` | Function timeout in seconds | `60` |
| `log_retention_days` | Log group retention; 0 never expires | `30` |
| `tags` | Tags for every taggable resource | `{}` |

## Outputs

| Name | Description |
| --- | --- |
| `function_arn` | ARN of the forwarder, for the receipt rule's Lambda action |
| `function_name` | Name of the forwarder function |
| `role_arn` | ARN of the execution role |
| `log_group_name` | Log group, one `forward_*` JSON line per message |
| `routes_parameter_name` | SSM parameter holding the routing document |
| `routes_parameter_arn` | ARN of that parameter |
| `sending_identity_arn` | SES identity ARN the role may send as |
| `lambda_permission_id` | Id of the SES invoke permission, for a receipt rule to depend on |

## Routing

The routing document is a JSON `String` parameter:

```json
{
  "routes": {
    "tyler@webbpulse.com": ["tyler@gmail.com"],
    "@carmodpicker.com": ["tyler@gmail.com"]
  },
  "default": ["tyler@gmail.com"]
}
```

A recipient is matched by exact address, then by `@domain`, then falls to `default`; keys are
compared case-insensitively. The destinations of every recipient are de-duplicated into one send,
split into calls of 50. The forwarding address and the received addresses themselves are never
destinations, which stops a route from looping back through the receipt rule.

A route to an empty list, such as `"qa@webbpulse.com": []`, beats the default and forwards nothing:
the message stays in the bucket and the function logs `forward_unrouted`. Because that lives in the
hand-edited parameter, durable test inboxes belong in `store_only_addresses` instead. A recipient on
that list, compared lowercased and without any plus tag, is removed before routing: a message only
to store-only addresses logs `forward_store_only` and sends nothing, and one that also names a
routed recipient is forwarded for that recipient alone. Give such an address its own receipt rule,
ahead of the catch-all and ending in a stop action, when it needs its own key prefix.

Terraform seeds the parameter from `routes` and `default_destinations` and then ignores its value,
so a new address or domain is an edit to the parameter, picked up within `routes_cache_seconds`,
with no deploy. A malformed edit makes the function raise rather than forward anywhere, and the
async invocation is retried twice before the event is discarded, so check the log group after an
edit.

## Header rewrite

| Header | Forward |
| --- | --- |
| From | `"<original display name> via <from_label>" <from_address>`; the original address stands in for a missing name, and a non-ASCII name is RFC 2047 encoded. A name sent as raw UTF-8 is read as such, and undecodable bytes become replacement characters |
| Reply-To | The original From, unless the message already has a Reply-To, which is kept. One with raw non-ASCII bytes is encoded, with the domain in IDNA form. If the address has no ASCII form, there is no Reply-To, and `reply_to_dropped` is logged with only the reason |
| Any other header with raw non-ASCII bytes | Encoded, so SES only receives ASCII headers |
| Return-Path, Sender, Message-ID, DKIM-Signature | Removed; SES sets its own Return-Path and Message-ID and signs with the forwarding domain's DKIM |
| Everything else | Unchanged, in order |

Only the header block is rewritten. The body is passed through byte for byte, so multipart
structure, encodings and attachments are never re-encoded.

## Spam rules (report only)

SES's verdicts miss phishing that authenticates as its own domain. Three rules look for it in every
message that is forwarded, and **hold nothing**: a match writes one `spam_rule_would_hold` line per rule,
carrying only `rule` and `sender_domain`, and the message is forwarded as usual. The rules run before the
send; if one raises, the function logs `spam_rules_failed` with the exception type and still forwards.

| Rule | Matches |
| --- | --- |
| `brand_impersonation` | The From display name claims Amazon, AWS, GitHub, Google or Microsoft, and the From domain is not one of that brand's domains or a subdomain |
| `brand_impersonation_no_dmarc` | The same, and the From domain has no usable DMARC record (SES verdict `GRAY`); logged as well as `brand_impersonation` |
| `rotating_prefix_domain` | A label of the From domain before the last has a `try`, `use` or `meet` prefix or a `works` suffix, with at least five other characters |

`rotating_prefix_domain` also matches legitimate companies, and one message cannot show that a domain
rotates, so it is a signal to read and not one to enforce alone. The brands and their domains are
`BRANDS` in `forwarder.py`. A brand's regional domains, such as `amazon.co.uk`, are not listed and are
reported.

## Attribution

The header rewrite is a Python port of `processMessage` from
[arithmetric/aws-lambda-ses-forwarder](https://github.com/arithmetric/aws-lambda-ses-forwarder),
MIT licensed, Copyright (c) 2015 Joe Turgeon. That project is the maintained reference forwarder,
but it is JavaScript and this module's Lambdas are Python 3.13 with no dependency beyond boto3.
The Python forwarders surveyed instead were small and unmaintained (HumbleForwarder, CC0, last
change 2021), archived (chrismarcellino/lambda-ses-email-forwarder), unlicensed or GPL, so the
rewrite is ported onto the standard library `email` package rather than adopted. The port keeps
the upstream approach of rewriting the header block and leaving the body alone, and departs from
it in quoting the new display name and appending `via <label>`, matching routes by address and
catch-all domain from SSM rather than a deployed map, dropping on the receipt verdicts, and
sending a notice for an oversized message.

## Gotchas

- **The S3 action must run before the Lambda action, in the same rule.** The function reads
  `<mail_object_prefix><messageId>` from `mail_bucket_name`, so the rule's `object_key_prefix` must
  equal `mail_object_prefix` and the bucket must match. A Lambda action alone carries no message
  body.
- **Use `invocation_type = "Event"`.** The function never stops the rule set, and an asynchronous
  invocation lets SES accept mail without waiting on S3 and SES round trips. A failed invocation is
  retried twice by Lambda, so an outage can produce a duplicate forward but not a lost one within
  the retry window.
- **The receipt rule must turn on scanning** (`scan_enabled = true`), or SES reports the spam and
  virus verdicts as `DISABLED` and only the DMARC verdict can drop a message. Only `FAIL` drops;
  `GRAY` and `PROCESSING_FAILED` are forwarded.
- **SES's spam filter flags some legitimate transactional mail**, such as Microsoft's verification
  codes, which pass SPF, DKIM and DMARC. `trusted_sender_domains` excuses a spam `FAIL` only when it
  is the sole failed verdict, DMARC passes (SPF or DKIM aligned with the From domain), and the one
  From address SES parsed is on a listed domain or its subdomain. A lookalike domain, a second From
  address or a DMARC `GRAY` still drops. Keep the list to vendors whose codes you wait on: anyone who
  controls a listed domain can reach the inbox past the spam filter.
- SES validates the Lambda action when the rule is created, so the rule must depend on the module
  (or `lambda_permission_id`) or the create fails with a permission error.
- `receipt_rule_arn` can be written as a string before the rule exists; referencing the rule
  resource's ARN would be a cycle.
- **SES v2 accepts at most 40 MiB per message, and the SES v1 `SendRawEmail` API only 10 MiB**, so
  the function sends through v2. A message larger than `max_message_bytes`, measured on the S3
  object and again after the rewrite, is not forwarded; the destinations get a short
  `[Too large to forward]` notice naming its sender, subject, size and S3 location instead, with
  Reply-To set to the sender. SES receiving itself accepts at most 40 MiB, so the notice is for the
  margin the rewrite adds, or for a lowered limit.
- The IAM action for a v2 `SendEmail` with raw content is `ses:SendRawEmail`, and SES authorizes it
  against the sending identity and the configuration set. A sandboxed account also authorizes every
  recipient as an identity, so until production access is granted, list the verified destination
  identities in `additional_send_resource_arns` or the send fails with `AccessDenied`, which reads
  like a quota problem but is not.
- `from_address` must be on a verified identity with DKIM, and that domain's DMARC passes because
  SES signs as it. The forward fails DMARC only if the forwarding domain's own setup does.
- The routing parameter is a free Standard `String` holding destination addresses, which are
  private but not secret. It is limited to 4 KB.
- Each message writes one JSON line: `forward_sent`, `forward_dropped` (with the failed verdicts),
  `forward_unrouted` or `forward_too_large`, plus `forward_spam_excused` before a trusted sender's
  spam `FAIL` is forwarded and `spam_rule_would_hold` before a message a spam rule matched is forwarded. A metric filter on `forward_dropped` is the cheap way
  to watch what the verdicts are discarding.
- The pytest suite lives in `test/` and runs in CI when this module is affected:
  `uvx --python 3.13 pytest -q -p no:cacheprovider test` from the module directory.
