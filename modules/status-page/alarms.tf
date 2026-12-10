module "generator_alarms" {
  source = "../api-alarms"
  count  = var.generator_alarms.enabled ? 1 : 0

  name_prefix         = local.function_name
  notification_emails = var.generator_alarms.notification_emails

  alarms = {
    api_5xx                  = false
    lambda_account_errors    = false
    lambda_account_throttles = false
  }

  lambda_function_name  = module.generator.function_name
  lambda_alarms_enabled = true

  tags = var.tags
}
