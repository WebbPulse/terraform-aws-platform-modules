terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

variable "notifications_enabled" {
  description = "Passed through to the module under test."
  type        = bool
  default     = null
}

resource "aws_sns_topic" "notifications" {
  name = "example-test-ses-notifications"
}

module "ses" {
  source = "../../.."

  configuration_set_name = "example-transactional"
  domain                 = "example.com"

  notification_topic_arn = aws_sns_topic.notifications.arn
  notifications_enabled  = var.notifications_enabled
}

output "configuration_set_name" {
  description = "Configuration set planned beside the topic."
  value       = module.ses.configuration_set_name
}
