# terraform-aws-lambda-placeholder-package

Builds the placeholder zip a Lambda function is created from before its first CI deploy. It creates
no resources: one `archive_file` zips `lambda/placeholder/package` on the Terraform runner.
`lambda-api` (`bootstrap_package = "placeholder"`, the default) and `lambda-function`
(`bootstrap_package = "placeholder"`, opt-in) both call it, so the package and the way it is zipped
live in one place.

## Usage

```hcl
module "placeholder" {
  source = "../lambda-placeholder-package"

  name = "lambda-function-${var.function_name}"
}

resource "aws_lambda_function" "this" {
  filename         = module.placeholder.output_path
  source_code_hash = module.placeholder.output_base64sha256

  lifecycle {
    ignore_changes = [filename, source_code_hash, s3_bucket, s3_key, s3_object_version]
  }
}
```

## The package

`run.sh` starts `lambda_api_placeholder.py`, a stdlib server behind the Lambda Web Adapter. The
adapter's readiness probe gets a 200, every forwarded HTTP request gets a 503 with `Retry-After: 60`,
and an event on the pass-through path has its connection dropped so its source retries it. A
handler other than `run.sh` fails to initialise.

The zip is built from the directory with `output_file_mode = "0755"`. `archive_file` drops that mode
on inline `source { content }` entries, and the adapter's `/opt/bootstrap` cannot exec a `run.sh`
without its execute bit, so the package must stay on disk. Its pytest suite is
`lambda/placeholder/test_placeholder.py`.

## Inputs

| Name | Description | Default |
|---|---|---|
| `name` | File name, without `.zip`, under the module's `.build` directory; distinct per caller | required |

## Outputs

| Name | Description |
|---|---|
| `output_path` | Local path of the zip, for `filename` |
| `output_base64sha256` | Base64 SHA-256 of the zip, for `source_code_hash` |
| `source_dir` | The on-disk package directory the zip is built from |
| `output_file_mode` | Mode of every zip entry, `0755` |
