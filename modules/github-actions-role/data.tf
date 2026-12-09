data "aws_partition" "current" {
  count = var.codeartifact_read == null ? 0 : 1
}

data "aws_region" "current" {
  count = local.needs_current_region ? 1 : 0
}
