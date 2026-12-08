terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

resource "aws_route53_zone" "example" {
  name = "example.com"
}

module "mail_domain" {
  source = "../../modules/ses-mail-domain"

  providers = {
    aws         = aws
    aws.records = aws
  }

  domain  = "example.com"
  zone_id = aws_route53_zone.example.zone_id

  spf_includes        = ["_spf.google.com"]
  dmarc_rua_addresses = ["dmarc-reports@example.com"]
  apex_mx_enabled     = false
}

output "written_record_fqdns" {
  description = "Records the module wrote into the zone."
  value       = module.mail_domain.written_record_fqdns
}

output "dkim_status" {
  description = "Easy DKIM status, SUCCESS once the CNAMEs resolve."
  value       = module.mail_domain.dkim_status
}
