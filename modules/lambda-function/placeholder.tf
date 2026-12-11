module "placeholder" {
  source = "../lambda-placeholder-package"
  count  = local.placeholder_bootstrap ? 1 : 0

  name = "lambda-function-${var.function_name}"
}
