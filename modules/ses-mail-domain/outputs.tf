output "identity_arn" {
  description = "ARN of the SES domain identity."
  value       = aws_sesv2_email_identity.this.arn
}

output "identity_name" {
  description = "The verified domain."
  value       = aws_sesv2_email_identity.this.email_identity
}

output "verified_for_sending" {
  description = "Whether SES reports the identity verified for sending, as read on the last refresh."
  value       = aws_sesv2_email_identity.this.verified_for_sending_status
}

output "dkim_status" {
  description = "Easy DKIM status SES reports, SUCCESS once all three CNAMEs resolve, as read on the last refresh."
  value       = aws_sesv2_email_identity.this.dkim_signing_attributes[0].status
}

output "dkim_tokens" {
  description = "Easy DKIM tokens, each published as a CNAME at <token>._domainkey.<domain>."
  value       = local.dkim_tokens
}

output "mail_from_domain" {
  description = "Custom MAIL FROM domain set on the identity."
  value       = local.mail_from_domain
}

output "apex_mx_target" {
  description = "Host the apex MX points at for SES inbound, inbound-smtp.<region>.amazonaws.com."
  value       = local.apex_mx_target
}

output "apex_spf_value" {
  description = "The apex SPF string, amazonses.com plus spf_includes."
  value       = local.spf_value
}

output "dmarc_value" {
  description = "The DMARC TXT value published at _dmarc.<domain>."
  value       = local.dmarc_value
}

output "dkim_records" {
  description = "The three Easy DKIM CNAMEs keyed dkim_0 to dkim_2, each an object of name, type, ttl and records."
  value       = local.dkim_records
}

output "mail_from_mx_record" {
  description = "MAIL FROM MX record as an object of name, type, ttl and records."
  value       = local.zone_owner_records.mail_from_mx
}

output "mail_from_spf_record" {
  description = "MAIL FROM SPF TXT record as an object of name, type, ttl and records."
  value       = local.zone_owner_records.mail_from_spf
}

output "apex_txt_record" {
  description = "Apex TXT record set, the SPF string followed by apex_txt_values, as an object of name, type, ttl and records."
  value       = local.zone_owner_records.apex_txt
}

output "dmarc_record" {
  description = "DMARC TXT record as an object of name, type, ttl and records."
  value       = local.zone_owner_records.dmarc
}

output "apex_mx_record" {
  description = "Apex MX record to SES inbound as an object of name, type, ttl and records, present whether or not apex_mx_enabled is set so it can be staged."
  value = {
    name    = var.domain
    type    = "MX"
    ttl     = var.record_ttl
    records = ["10 ${local.apex_mx_target}"]
  }
}

output "external_records" {
  description = "Every record the domain needs that this module did not write, keyed by purpose: dkim_0 to dkim_2, mail_from_mx, mail_from_spf, apex_txt, dmarc and, when apex_mx_enabled, apex_mx. Each is an object of name, type, ttl and records, ready for the zone owner's for_each."
  value       = local.external_records
}

output "written_record_fqdns" {
  description = "FQDNs of the records this module wrote."
  value       = concat([for record in aws_route53_record.dkim : record.fqdn], [for record in aws_route53_record.zone_owner : record.fqdn])
}
