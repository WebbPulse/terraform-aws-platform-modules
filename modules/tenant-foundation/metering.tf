locals {
  metering_targets = local.metering_enabled ? {
    usage-report = {
      function_arn        = var.metering.reporter_function_arn
      schedule_expression = var.metering.report_schedule_expression
      task                = "report_usage"
      description         = "Hourly: report one Stripe meter event per org, meter and hour."
    }
    usage-reconcile = {
      function_arn        = var.metering.reconciler_function_arn
      schedule_expression = var.metering.reconcile_schedule_expression
      task                = "reconcile_usage"
      description         = "Daily: compare usage ledger totals with Stripe and alarm on drift."
    }
  } : {}

  metering_function_arns = distinct(flatten([
    for target in values(local.metering_targets) : [
      target.function_arn,
      "${target.function_arn}:*",
    ]
  ]))
}

data "aws_iam_policy_document" "scheduler_trust" {
  count = local.metering_enabled ? 1 : 0

  statement {
    sid     = "SchedulerAssume"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "scheduler" {
  count = local.metering_enabled ? 1 : 0

  statement {
    sid       = "InvokeMeteringFunctions"
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = local.metering_function_arns
  }
}

resource "aws_iam_role" "scheduler" {
  count = local.metering_enabled ? 1 : 0

  name               = "${local.name_prefix}-metering-scheduler"
  description        = "EventBridge Scheduler role invoking the ${local.name_prefix} usage reporter and reconciliation."
  assume_role_policy = data.aws_iam_policy_document.scheduler_trust[0].json
  tags               = var.tags
}

resource "aws_iam_role_policy" "scheduler" {
  count = local.metering_enabled ? 1 : 0

  name   = "invoke-metering-functions"
  role   = aws_iam_role.scheduler[0].id
  policy = data.aws_iam_policy_document.scheduler[0].json
}

resource "aws_scheduler_schedule" "metering" {
  for_each = local.metering_targets

  name                         = "${local.name_prefix}-${each.key}"
  description                  = each.value.description
  schedule_expression          = each.value.schedule_expression
  schedule_expression_timezone = "UTC"
  state                        = "ENABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = each.value.function_arn
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({ source = "webbpulse.metering", task = each.value.task })

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 3
    }
  }
}
