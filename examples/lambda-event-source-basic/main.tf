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

module "jobs_queue" {
  source = "../../modules/sqs-queue"

  name = "example-staging-jobs"

  consumer_timeout_seconds   = 30
  visibility_timeout_seconds = 180
}

module "worker_event_sources" {
  source = "../../modules/lambda-event-source"

  function_name            = "arn:aws:lambda:us-west-2:123456789012:function:example-staging-worker"
  function_qualifier       = "live"
  role_name                = "example-staging-worker"
  function_timeout_seconds = 30

  event_sources = {
    jobs = {
      source_arn                       = module.jobs_queue.queue_arn
      function_qualifier               = "jobs"
      maximum_concurrency              = 5
      queue_visibility_timeout_seconds = module.jobs_queue.visibility_timeout_seconds
    }
    users = {
      source_arn                 = "arn:aws:dynamodb:us-west-2:123456789012:table/example-staging-users/stream/2026-09-13T00:00:00.000"
      filter_patterns            = [jsonencode({ eventName = ["REMOVE"] })]
      parallelization_factor     = 2
      on_failure_destination_arn = module.jobs_queue.dead_letter_queue_arn
    }
  }
}
