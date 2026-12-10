# terraform-aws-status-page

A product status page that costs nothing at rest: a private S3 bucket behind CloudFront, a generator
Lambda that re-renders the page whenever one of a component's CloudWatch alarms changes state, a
small on-demand DynamoDB table for incident notes and component history, and an IAM-authenticated
Function URL operators post incident notes to. There is no status-page vendor.

It composes four sibling modules: `spa-frontend` for the bucket and distribution, `lambda-function`
for the generator, `dynamodb-tables` for the incidents table and, when asked, `api-alarms` for
alarms on the generator itself. The generator's code lives in webbpulse-python
(`webbpulse.status_page`); this module embeds none and takes the deployable artifact as an input, so
a product brings only configuration.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/status-page`.

## Usage

```hcl
module "status" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/status-page"
  version = "~> 2.58"

  name  = "example-production-status"
  title = "Example status"

  components = {
    api = {
      name       = "Control API"
      position   = 1
      alarm_arns = [module.alarms.alarm_arns[0]]
    }
  }

  domain              = "status.example.com"
  acm_certificate_arn = aws_acm_certificate_validation.status.certificate_arn
  create_dns_record   = true
  zone_id             = data.aws_route53_zone.this.zone_id

  generator = {
    code = {
      s3_bucket = module.artifacts.bucket_name
      s3_key    = "status-page/webbpulse-status-page.zip"
    }
  }
}

resource "aws_iam_role_policy" "operator" {
  name   = "status-page-operator"
  role   = aws_iam_role.operator.id
  policy = module.status.operator_policy_json
}
```

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Bucket name and prefix of every other name, 3 to 40 characters | required |
| `title` | Page heading, `STATUS_PAGE_TITLE` | required |
| `components` | Map of 1 to 49 component keys to `{ name, description, position, alarm_arns }` | required |
| `domain` | Hostname the page is served at; null uses the CloudFront hostname | `null` |
| `acm_certificate_arn` | us-east-1 certificate covering `domain`; required with `domain` | `null` |
| `create_dns_record` | Write the alias records for `domain` in `zone_id` | `false` |
| `zone_id` | Hosted zone for the alias records | `null` |
| `price_class` | CloudFront price class | `"PriceClass_100"` |
| `generator` | Artifact and runtime settings of the generator Lambda, see below | required |
| `refresh_schedule_expression` | Scheduled re-render; null for none | `"rate(1 hour)"` |
| `cache_max_age_seconds` | `Cache-Control` max-age on every object, 0 to 300 | `60` |
| `invalidate_on_change` | Grant and request CloudFront invalidations when a status changes | `false` |
| `history_days` | Days of history kept through the table TTL | `90` |
| `incidents_point_in_time_recovery` | PITR on the incidents table | `false` |
| `incidents_deletion_protection` | Deletion protection on the incidents table | `false` |
| `operator_endpoint_enabled` | Create the AWS_IAM Function URL for incident notes | `true` |
| `generator_alarms` | `{ enabled, notification_emails }` for errors and throttles alarms on the generator | `{}` (off) |
| `content_security_policy_mode` | `enforce`, `report_only` or `off` | `"enforce"` |
| `tags` | Tags on every taggable resource | `{}` |

`generator` takes `code` (required, the same shapes as `lambda-function`'s `code`), `package_type`
(`Zip`), `runtime` (`python3.13`), `handler` (`webbpulse.status_page.handler.handler`),
`image_config`, `architectures` (`["arm64"]`), `memory_size` (`256`), `timeout` (`30`),
`log_retention_days` (`14`), `tracing_mode` (`PassThrough`) and `environment_variables` (`{}`). An
Image needs `code.image_uri` pinned by digest, and `runtime` and `handler` are then ignored.

## Outputs

| Name | Description |
| --- | --- |
| `page_url` | Public URL of the page |
| `bucket_name` | Bucket the generator publishes into |
| `bucket_arn` | ARN of the bucket |
| `distribution_id` | CloudFront distribution id |
| `distribution_arn` | ARN of the distribution |
| `distribution_domain_name` | CloudFront hostname, for a record written elsewhere |
| `distribution_hosted_zone_id` | CloudFront zone id, for a record written elsewhere |
| `function_name` | Generator function name, for the deploy pipeline |
| `function_arn` | Generator function ARN |
| `role_name` | Generator execution role name |
| `role_arn` | Generator execution role ARN |
| `log_group_name` | Generator log group |
| `table_name` | Incidents table name |
| `table_arn` | Incidents table ARN |
| `handler_environment` | The `STATUS_PAGE_*` map the generator receives |
| `alarm_rule_names` | EventBridge rule name per component key |
| `refresh_rule_name` | Scheduled refresh rule name, or null |
| `operator_endpoint_url` | Function URL for incident notes, or null |
| `operator_policy_json` | Policy to attach to the operator role |
| `generator_alarm_names` | Generator alarm names, empty when off |
| `generator_alarm_topic_arn` | Generator alarm topic, or null |

## Handler contract

The generator receives three kinds of event, all on one function:

1. The native EventBridge `CloudWatch Alarm State Change` event. Each component has its own rule
   matching exactly its `alarm_arns`, so `resources[0]` is always a listed alarm.
2. The scheduled refresh, with the constant input `{"status_page": "refresh"}`.
3. A Function URL request, payload format 2.0, signed with SigV4 by a caller holding
   `operator_policy_json`.

Every one of them re-renders the whole page from `cloudwatch:DescribeAlarms` and the table, so
events that arrive out of order converge. The environment is:

| Variable | Value |
| --- | --- |
| `STATUS_PAGE_NAME` | `name` |
| `STATUS_PAGE_TITLE` | `title` |
| `STATUS_PAGE_URL` | `page_url` |
| `STATUS_PAGE_BUCKET` | The page bucket; the role may only `s3:PutObject` into it |
| `STATUS_PAGE_DISTRIBUTION_ID` | The distribution id |
| `STATUS_PAGE_INVALIDATE_ON_CHANGE` | `"true"` or `"false"` |
| `STATUS_PAGE_CACHE_MAX_AGE_SECONDS` | `cache_max_age_seconds` as a string |
| `STATUS_PAGE_TABLE_NAME` | The incidents table, read-write on it and its indexes |
| `STATUS_PAGE_HISTORY_DAYS` | `history_days` as a string |
| `STATUS_PAGE_COMPONENTS` | JSON array of `{ key, name, description, alarm_arns }` in page order |

The handler writes `index.html` and `status.json` with `Cache-Control: public, max-age=<seconds>`.
The incidents table is keyed `pk`/`sk` with a `gsi1` index on `gsi1pk`/`gsi1sk` and a TTL on
`expires_at`.

## Gotchas

- The alarms must be in the same account and region as the module. CloudWatch sends alarm state
  changes only to the default event bus of the alarm's own account and region, so a rule here never
  sees an alarm elsewhere.
- A fresh deploy shows nothing until the first render: the first alarm change, the first scheduled
  refresh or a manual invoke of `function_name`.
- The `generator.code` object is only the seed package. Later code changes are ignored, so ship new
  handler versions with `UpdateFunctionCode` from the deploy pipeline, as with `lambda-function`.
- `STATUS_PAGE_COMPONENTS` lives in the Lambda environment, which is capped at 4 KB, so the encoded
  `components` map is limited to 3,000 characters. The handler publishes every component in one
  DynamoDB transaction, capped at 100 actions, so a page holds at most 49 components.
- `generator.reserved_concurrency` is off by default. The handler is order-safe at any concurrency,
  so a reservation of 1 is only defence in depth, and it fails to apply in an account whose
  concurrency quota would drop below 10 unreserved executions.
- The default Content-Security-Policy is enforced, with `default-src 'self'` and no inline script.
  A handler that renders inline script needs `content_security_policy_mode = "report_only"`.
- Renaming a component key replaces its rule, target and permission. Changing `name` replaces
  every resource, the bucket included.
- The page and its alarms share a region, so a full regional outage takes the page down with the
  product. That is the trade for costing nothing at rest.
