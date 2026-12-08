locals {
  region = data.aws_region.current.region

  mail_from_domain = "${var.mail_from_subdomain}.${var.domain}"
  dmarc_name       = "_dmarc.${var.domain}"

  dkim_tokens = aws_sesv2_email_identity.this.dkim_signing_attributes[0].tokens

  spf_value       = join(" ", concat(["v=spf1", "include:amazonses.com"], [for include in var.spf_includes : "include:${include}"], ["~all"]))
  dmarc_rua       = coalesce(var.dmarc_rua_addresses, ["dmarc@${var.domain}"])
  dmarc_value     = "v=DMARC1; p=${var.dmarc_policy}; rua=${join(",", [for address in local.dmarc_rua : "mailto:${address}"])}"
  apex_mx_target  = "inbound-smtp.${local.region}.amazonaws.com"
  mail_from_mx_to = "feedback-smtp.${local.region}.amazonses.com"

  dkim_records = {
    for index in range(3) : "dkim_${index}" => {
      name    = "${local.dkim_tokens[index]}._domainkey.${var.domain}"
      type    = "CNAME"
      ttl     = var.record_ttl
      records = ["${local.dkim_tokens[index]}.dkim.amazonses.com"]
    }
  }

  zone_owner_records = merge(
    {
      mail_from_mx = {
        name    = local.mail_from_domain
        type    = "MX"
        ttl     = var.record_ttl
        records = ["10 ${local.mail_from_mx_to}"]
      }
      mail_from_spf = {
        name    = local.mail_from_domain
        type    = "TXT"
        ttl     = var.record_ttl
        records = ["v=spf1 include:amazonses.com ~all"]
      }
      apex_txt = {
        name    = var.domain
        type    = "TXT"
        ttl     = var.record_ttl
        records = concat([local.spf_value], var.apex_txt_values)
      }
      dmarc = {
        name    = local.dmarc_name
        type    = "TXT"
        ttl     = var.record_ttl
        records = [local.dmarc_value]
      }
    },
    var.apex_mx_enabled ? {
      apex_mx = {
        name    = var.domain
        type    = "MX"
        ttl     = var.record_ttl
        records = ["10 ${local.apex_mx_target}"]
      }
    } : {}
  )

  write_dkim       = var.record_mode != "none"
  write_zone_owner = var.record_mode == "all"

  written_zone_owner_records = local.write_zone_owner ? local.zone_owner_records : {}
  external_records = merge(
    local.write_dkim ? {} : local.dkim_records,
    local.write_zone_owner ? {} : local.zone_owner_records,
  )
}
