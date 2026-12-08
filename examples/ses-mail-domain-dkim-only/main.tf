terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

variable "zone_id" {
  description = "Hosted zone for example.com, owned by another account."
  type        = string
}

variable "dkim_writer_role_arn" {
  description = "Role in the zone's account that may write CNAMEs on *._domainkey.example.com and nothing else."
  type        = string
}

provider "aws" {
  region = "us-west-2"
}

provider "aws" {
  alias  = "dkim_writer"
  region = "us-west-2"

  assume_role {
    role_arn = var.dkim_writer_role_arn
  }
}

module "mail_domain" {
  source = "../../modules/ses-mail-domain"

  providers = {
    aws         = aws
    aws.records = aws.dkim_writer
  }

  domain      = "example.com"
  zone_id     = var.zone_id
  record_mode = "dkim_only"
}

output "external_records" {
  description = "Records the zone owner publishes as data: MAIL FROM MX and TXT, apex TXT and DMARC."
  value       = module.mail_domain.external_records
}
