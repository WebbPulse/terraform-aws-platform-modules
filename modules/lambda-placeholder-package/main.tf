data "archive_file" "this" {
  type             = "zip"
  source_dir       = "${path.module}/lambda/placeholder/package"
  excludes         = ["__pycache__", "__pycache__/*"]
  output_path      = "${path.module}/.build/${var.name}.zip"
  output_file_mode = "0755"
}
