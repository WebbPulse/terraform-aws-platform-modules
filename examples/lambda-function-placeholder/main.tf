terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.100, < 7.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

module "check_worker" {
  source = "../../modules/lambda-function"

  function_name = "example-staging-check-worker"

  runtime       = "python3.13"
  handler       = "run.sh"
  architectures = ["arm64"]
  memory_size   = 512
  timeout       = 60

  layers = ["arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:25"]

  bootstrap_package = "placeholder"

  environment_variables = {
    AWS_LAMBDA_EXEC_WRAPPER = "/opt/bootstrap"
    APP_ENVIRONMENT         = "staging"
  }

  enable_log_write = true

  tags = { Name = "example-staging-check-worker" }
}

output "function_name" {
  description = "Name of the worker, which the zip CI's deploy job updates after the placeholder."
  value       = module.check_worker.function_name
}
