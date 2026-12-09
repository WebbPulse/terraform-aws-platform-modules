data "aws_partition" "current" {
  count = local.needs_partition ? 1 : 0
}

data "aws_region" "current" {
  count = local.needs_current_region ? 1 : 0
}

data "aws_caller_identity" "current" {
  count = local.needs_caller_account ? 1 : 0
}
