resource "aws_cloudfront_public_key" "signing" {
  name_prefix = "${var.name}-access-gate-"
  comment     = "Verifies the signed cookies the ${var.name} access gate issues."
  encoded_key = local.signing_public_key_pem

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudfront_key_group" "signing" {
  name    = "${var.name}-access-gate"
  comment = "Trusted key group for the ${var.name} access gate. Attach to every behavior that must require a session."
  items   = [aws_cloudfront_public_key.signing.id]
}

resource "aws_cloudfront_origin_access_control" "login" {
  name                              = "${var.name}-access-gate-login"
  description                       = "SigV4-signs CloudFront requests to the ${var.name} access gate login function URL."
  origin_access_control_origin_type = "lambda"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "handler" {
  for_each = var.viewer_request_handlers

  name    = "${var.name}-access-gate-${each.key}"
  runtime = "cloudfront-js-2.0"
  comment = "Sends viewers without a live access gate session to ${var.auth_path_prefix}login; runs the ${each.key} application handler first."
  publish = true

  key_value_store_associations = length(each.value.key_value_store_arns) > 0 ? each.value.key_value_store_arns : null

  code = templatefile("${path.module}/cloudfront_functions/gate.js.tftpl", {
    app_handler = each.value.handler_js == "" ? local.default_app_handler : each.value.handler_js
    auth_prefix = var.auth_path_prefix
    api_prefix  = var.api_path_prefix

    unsigned_document_routes = var.unsigned_document_routes
    signing_key_pair_id      = var.unsigned_document_routes ? aws_cloudfront_public_key.signing.id : ""
  })
}

resource "aws_cloudfront_function" "gate" {
  name    = "${var.name}-access-gate"
  runtime = "cloudfront-js-2.0"
  comment = "Sends viewers without a live access gate session to ${var.auth_path_prefix}login; runs the application handler first."
  publish = true

  code = templatefile("${path.module}/cloudfront_functions/gate.js.tftpl", {
    app_handler = var.viewer_request_handler_js == "" ? local.default_app_handler : var.viewer_request_handler_js
    auth_prefix = var.auth_path_prefix
    api_prefix  = var.api_path_prefix

    unsigned_document_routes = var.unsigned_document_routes
    signing_key_pair_id      = var.unsigned_document_routes ? aws_cloudfront_public_key.signing.id : ""
  })
}
