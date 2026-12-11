locals {
  count = var.enabled ? 1 : 0

  validation_wait_count = var.enabled && var.wait_for_validation ? 1 : 0

  domain_validation_options = var.enabled ? aws_acm_certificate.this[0].domain_validation_options : []

  selected_record_domains = var.validation_record_domains == null ? [] : var.validation_record_domains

  validation_records = {
    for dvo in local.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    } if var.validation_record_domains == null || contains(local.selected_record_domains, dvo.domain_name)
  }

  unvalidated_domain_validation_options = [
    for dvo in local.domain_validation_options : dvo
    if !(var.validation_record_domains == null || contains(local.selected_record_domains, dvo.domain_name))
  ]
}
