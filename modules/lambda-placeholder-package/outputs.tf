output "output_path" {
  description = "Local path of the placeholder zip, for aws_lambda_function.filename."
  value       = data.archive_file.this.output_path
}

output "output_base64sha256" {
  description = "Base64 SHA-256 of the placeholder zip, for aws_lambda_function.source_code_hash."
  value       = data.archive_file.this.output_base64sha256
}

output "source_dir" {
  description = "Directory the zip is built from: the on-disk package, never inline content, so run.sh keeps its execute bit."
  value       = data.archive_file.this.source_dir
}

output "output_file_mode" {
  description = "File mode every zip entry carries, 0755 so the Web Adapter can exec run.sh."
  value       = data.archive_file.this.output_file_mode
}
