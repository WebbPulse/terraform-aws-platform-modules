# terraform-aws-s3-download-cutoff

Pauses downloads through signed links from one S3 bucket when too much is read from it, so a shared
link cannot run up an unlimited transfer bill. Budgets and cost alarms lag by hours; this counts the
bucket's reads from a CloudTrail trail of its own, usually within about ten minutes.

The trail records only `GetObject` calls on this bucket made with the listed roles. Each log file it writes
starts a function, which also runs every five minutes. When bytes or requests pass a limit over 5 minutes
or 24 hours, it attaches a deny policy to every role that can read the bucket. S3 checks a signed link
against its signer's current permissions, so links already handed out stop working too. Uploads, and reads
the application makes itself, keep working. Objects that are public or served by CloudFront through an
origin access control are not covered.

Bytes are counted for signed links only. Requests are counted for every recorded read, refused ones and the
application's own included, because CloudTrail bills each one. During a pause the function stops the trail,
so a flood of refused links adds no CloudTrail charges. It starts the trail again before it reopens
downloads. It can start and stop no other trail.

Consumed as `terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/s3-download-cutoff`.

## Usage

```hcl
module "download_cutoff" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/s3-download-cutoff"
  version = "~> 2.114"

  name              = "example-staging"
  bucket_name       = module.files_bucket.bucket_name
  reader_role_arns  = [aws_iam_role.api.arn, aws_iam_role.worker.arn]
  reopen_generation = 0
  alarm_topic_arn   = module.alarms.sns_topic_arn
}
```

`reader_role_arns` must name every role that can read the bucket. A role left out keeps serving signed
links during a pause. Each role needs one free slot in its managed policy quota, and nothing else may
manage its attachments exclusively (`aws_iam_role_policy_attachments_exclusive` or
`managed_policy_arns`), because an apply would then lift the pause.

## Reopening

A pause never lifts by itself. Raise `reopen_generation` by one through a reviewed change and apply it.
The function starts the trail and removes the policy on its next run, and sends a second alert once no role
has it, usually within fifteen minutes. Counting then restarts from zero.

- Each number works once. One applied while downloads are open is used up and cannot lift a later pause.
- An apply that leaves the number alone leaves the pause alone.
- If the stored state is missing or unreadable, the function fails, raises its alarm and lifts nothing.
- Do not remove a role from the list, replace it or destroy this module during a pause. The policy stays
  on a removed role, and reopening fails until the role is listed again.

## Alerts

All of them go to `alarm_topic_arn`: a warning at half of any limit (at most one a day), the pause with
the steps to reopen, the reopening, and one alarm. The alarm fires when a run fails or when none has
happened for ten minutes. A run fails when, among others:

- a role could not be blocked or released, or the trail could not be stopped or started. Each later run
  tries again;
- the trail was stopped while downloads were open. The function starts it again;
- a log file could not be read, or a read did not say how much was sent;
- no read has been recorded for an hour. After 30 quiet minutes the function downloads a 1 KB test object,
  so a quiet bucket still shows that records arrive.

CloudTrail delivers log files about every five minutes on average and does not guarantee it. The function
cannot act before they arrive. Set the limits with that delay in mind.

Two kinds of download are never counted: those in a log file that arrives more than an hour late, and those
made after a reopening releases the roles but before the next run restarts the count, normally about five
minutes.

## Records and privacy

The log files hold IP addresses and object keys. They stay in a private bucket, `<name>-dl-cutoff-<account>`,
and expire after `log_retention_days`. The module lets only the trail write them and the function read them;
anyone else needs read access to S3 in the account. The function never logs or sends their contents.

## Telling users

`state_parameter_name` holds JSON whose `tripped` field is `true` during a pause. An application can read
it to show a message instead of the S3 error.

## Cost

About $0.15 a month for a quiet bucket, most of it the alarm, and up to about $0.25 once the account has used
its free Lambda allowance. CloudTrail data events cost $0.10 per 100,000,
so the default limit of 200,000 requests a day bounds them at about $6 a month. A flood costs about $1 per
million requests until the pause, and nothing in CloudTrail after it. S3's own charge for refused requests
is separate, and this module does not limit it.
