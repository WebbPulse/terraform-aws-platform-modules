terraform {
  required_version = ">= 1.10"
}

module "access" {
  source  = "terraform.webbpulse.com/WebbPulse/platform-modules/aws//modules/dynamodb-access-policy"
  version = "2.67.0"

  access = {
    read_write = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
    read_only  = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users"]
    streams    = ["arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-issues"]
  }
}

output "policy_json" {
  description = "The rendered DynamoDB access policy."
  value       = module.access.json
}
