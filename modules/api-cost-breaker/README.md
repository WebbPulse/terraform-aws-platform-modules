# terraform-aws-api-cost-breaker

Closes one API Gateway API within a few minutes when it takes far more requests than it should, and
reopens it by itself. It watches request counts, because billing data can arrive a day late.

It closes the API in two cases:

- **A trip point is passed**, by default 15,000 requests in one minute or 25,000 in five. The API
  reopens after a cool-down of 15 minutes, then 60, then 240 for repeats within 24 hours. Every later
  trip waits 240 minutes again, and sends a "repeated trips, someone should look" alert.
- **The month's request limit is passed.** You choose the limit. It catches a flood too slow for a trip
  point, and bounds what repeated trips can add up to. The API then stays closed until 00:00 UTC on the
  first of the next month, which can be weeks away. It reopens by itself then, or earlier if someone
  reopens it.

Closed means a throttle of zero on every route except those in `protected_routes`, which keep a small
limit of their own. Each change sends an alert to an existing SNS topic.

Works with HTTP APIs and WebSocket APIs. Use one module block per API.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/api-cost-breaker`.

## Usage

Move the stage's limits from `http-api` to this module, and pass its outputs back:

```hcl
module "api_cost_breaker" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/api-cost-breaker"
  version = "~> 2.113"

  name            = "example-production"
  api_id          = module.api.api_id
  alarm_topic_arn = module.alarms.sns_topic_arn

  throttling_rate_limit  = 150
  throttling_burst_limit = 300
  monthly_request_limit  = 500000

  protected_routes = {
    "POST /webhooks" = { throttling_rate_limit = 10, throttling_burst_limit = 500 }
  }
}

module "api" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/http-api"
  version = "~> 2.113"

  throttling_rate_limit  = module.api_cost_breaker.throttling_rate_limit
  throttling_burst_limit = module.api_cost_breaker.throttling_burst_limit
  route_settings         = module.api_cost_breaker.route_settings
  # ...
}
```

The two blocks refer to each other without a cycle, because the limits depend only on the breaker's
state parameter. Do not add `depends_on` between them, which would create one.

## Reopening it early

The breaker has no manual commands. To reopen an API before it reopens by itself:

1. Read the alert and find the cause. If a trip alarm is still firing, the API closes again.
2. Open a pull request that raises `reopen_generation` by one on that API's module block.
3. Have it reviewed and apply it. The plan changes only the function's environment.

The API reopens within about two minutes of the apply, and the day's trips are forgotten. The function
remembers the number, so later applies reopen nothing. Raising it while the API is open does nothing.

After a monthly closure this also allows one more full `monthly_request_limit`. To allow less, raise
`monthly_request_limit` above the month's count in the same pull request: counting then goes on from
where it was. Raising the limit alone does not reopen a closed API.

**"Shut by something else"** means every route is at zero and the breaker did not do it. It sends that
alert once and never reopens the API by itself. Find the cause before you raise `reopen_generation`.

To prove the breaker in staging, lower a trip point for a while so that ordinary traffic passes it. Check
that an ordinary route answers 429 and a protected one still works, then put the trip point back and wait
for the cool-down. It needs no load test.

## Inputs

| Name | Description | Default |
| --- | --- | --- |
| `name` | Prefix for every resource; distinct for each API in an account | required |
| `api_id` | Id of the API to guard | required |
| `stage_name` | The stage whose throttles the breaker owns | `"$default"` |
| `protocol_type` | `HTTP` counts `Count`; `WEBSOCKET` counts `ConnectCount` plus `MessageCount` | `"HTTP"` |
| `alarm_topic_arn` | Existing SNS topic for alerts. Topics encrypted with a customer managed key are not supported | required |
| `throttling_rate_limit` | Default requests per second while open | required |
| `throttling_burst_limit` | Default burst while open | required |
| `route_settings` | Per-route settings while open, in `http-api`'s shape | `{}` |
| `protected_routes` | Routes that keep working while closed, each with its own rate and burst for that time | `{}` |
| `protected_minutes_per_month` | Closed minutes in a month that protected routes stay open for, before they close too | `1440` |
| `trip_points` | Map of `requests` within `period_seconds` that closes the API | 15,000 in 60 s, 25,000 in 300 s |
| `cooldown_minutes` | Wait after each trip within 24 hours; later trips repeat the last entry and alert that someone should look | `[15, 60, 240]` |
| `reopen_generation` | Raise it by one to reopen a closed API early, once | `0` |
| `monthly_request_limit` | Requests let through in a calendar month before closing | required |
| `warning_percentages` | Percentages of the monthly limit that send an alert, once each a month | `[50, 80]` |
| `log_retention_days` | Log group retention | `30` |
| `tags` | Tags for every taggable resource | `{}` |

## Outputs

| Name | Description |
| --- | --- |
| `throttling_rate_limit`, `throttling_burst_limit`, `route_settings` | What the stage should have right now. Pass these to the stage |
| `mode` | `open`, `cooling` or `month`, as of the plan's refresh |
| `function_name`, `function_arn` | The breaker function |
| `role_arn` | The function's execution role |
| `state_parameter_name` | SSM parameter holding the state |
| `log_group_name` | The function's log group |
| `alarm_names` | One alarm per trip point, plus `errors` and `stalled` |

## Gotchas

- **Pass the outputs to the stage, not your inputs.** The outputs follow the breaker's state, so an
  apply while the API is closed plans no change. With the inputs, every apply would reopen the API until
  the next run closed it again.
- **Choose trip points from real traffic.** Keep them at about three times the busiest minute and five
  minutes, and `monthly_request_limit` at two to three times a busy month. A product that grows past
  them closes itself. The `warning_percentages` alerts are the warning.
- **To raise a monthly limit, open a normal pull request** that changes `monthly_request_limit`, and apply
  it before the API closes. Add the limits of every API that shares the budget first. Once the API has
  closed, raise `reopen_generation` as well.
- **The monthly limits of all your APIs add up.** Each one only bounds its own API. Multiply every limit by
  what a request costs you, add them together and compare that with the budget they share.
- **The monthly limit can be passed by a few minutes of traffic.** Counting lags by up to ten minutes.
  Protected routes add up to their own rate for `protected_minutes_per_month`.
- **Give it every route limit.** A route with a limit the breaker was not given closes with the rest, and
  reopens with the default limit. The alert names it. So a throttle of zero set outside this module does
  not disable a route for good: it comes back after the next closure. Remove the route, or list it in
  `route_settings` at zero.
- **If closing works but recording it fails**, the next run closes it again and records it, or reopens it
  when the flood has ended. Without protected routes it cannot tell its own zeros from someone else's, so
  it leaves the API closed and sends the "shut by something else" alert.
- **It reserves one Lambda execution.** AWS refuses that when the account's concurrency limit is too low to
  leave 100 unreserved. Accounts that start with a limit of 10 need a quota increase first.
- **It starts with the month so far.** On the first run it counts the requests since the first of the
  month, so check that total before adopting it late in a busy month.
- **Closing takes a few minutes.** CloudWatch metrics lag by one to three minutes and the function runs
  once a minute. The stage's throttles limit the cost until then, and they apply per route, so a low
  default matters.
- **Refused requests may still be billed.** AWS does not say whether a throttled HTTP API request is
  charged. Closing the API stops Lambda, DynamoDB and log costs either way.
- **Unmatched paths and CloudFront are not covered.** The breaker controls one API stage only.
- **The function's role can change its own stage and nothing else in API Gateway.** IAM cannot narrow
  that to throttles alone, so the role could also change that stage's other settings. The function
  writes only the throttles.
- **It costs about $0.50 a month for each API**, mostly its four alarms.
