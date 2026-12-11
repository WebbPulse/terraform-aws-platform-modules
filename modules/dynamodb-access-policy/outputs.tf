output "enabled" {
  description = "Whether access names any table. False means json is null and no policy should be created."
  value       = local.enabled
}

output "json" {
  description = "The rendered IAM policy document. Null when access names no table, so a caller cannot attach an empty document."
  value       = local.policy_json
}
