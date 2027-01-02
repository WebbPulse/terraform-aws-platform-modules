terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

module "download_cutoff" {
  source = "../../modules/s3-download-cutoff"

  name              = "example"
  bucket_name       = "example-files"
  reader_role_arns  = ["arn:aws:iam::123456789012:role/example-api"]
  reopen_generation = 0
  alarm_topic_arn   = "arn:aws:sns:us-west-2:123456789012:alarms"

  limits = {
    bytes_per_5_minutes = 2000000000
    bytes_per_day       = 10000000000
  }
}

output "state_parameter_name" {
  description = "Read this to tell users that downloads are paused."
  value       = module.download_cutoff.state_parameter_name
}
