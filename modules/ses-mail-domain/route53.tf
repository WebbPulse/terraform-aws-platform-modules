resource "aws_route53_record" "dkim" {
  provider = aws.records

  count = local.write_dkim ? 3 : 0

  zone_id         = var.zone_id
  name            = local.dkim_records["dkim_${count.index}"].name
  type            = "CNAME"
  ttl             = var.record_ttl
  records         = local.dkim_records["dkim_${count.index}"].records
  allow_overwrite = var.allow_overwrite
}

resource "aws_route53_record" "zone_owner" {
  provider = aws.records

  for_each = local.written_zone_owner_records

  zone_id         = var.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = each.value.ttl
  records         = each.value.records
  allow_overwrite = var.allow_overwrite
}
