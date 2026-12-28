check "api_live_alias_serves_current_configuration" {
  data "aws_lambda_function" "api_live" {
    function_name = local.api_function_name
    qualifier     = var.alias_name
  }

  assert {
    condition = !var.check_live_alias || !local.ci_managed || data.aws_lambda_function.api_live.version == "$LATEST" || alltrue([
      for field, desired in local.api_live_fields : desired == jsonencode(data.aws_lambda_function.api_live[field])
    ])
    error_message = "${local.api_function_name}:${var.alias_name} serves version ${data.aws_lambda_function.api_live.version}, whose ${join(", ", [for field, desired in local.api_live_fields : field if desired != jsonencode(data.aws_lambda_function.api_live[field])])} differ from this configuration. With code_delivery ci Terraform updates $LATEST only, ${var.publish_settings_changes ? "and publish_settings_changes publishes the change when it applies; if this shows with no change pending, re-run the product's deploy workflow." : "so the change serves after the deploy job next publishes; re-run the product's deploy workflow if no code change is coming."}"
  }
}
