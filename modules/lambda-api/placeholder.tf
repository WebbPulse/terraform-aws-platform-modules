data "archive_file" "placeholder" {
  count = local.placeholder_bootstrap ? 1 : 0

  type             = "zip"
  source_dir       = "${path.module}/lambda/placeholder/package"
  excludes         = ["__pycache__", "__pycache__/*"]
  output_path      = "${path.module}/.build/lambda-api-placeholder.zip"
  output_file_mode = "0755"
}
